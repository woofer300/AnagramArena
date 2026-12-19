import Foundation
import Testing
@testable import AnagramArena

@MainActor
private final class TestTurnPort: TurnTransport {
    var snapshot = TurnSnapshot(id: "test-ID", opponent: opponent, mine: true, limit: 65_536)
    var writes: [TurnWrite] = []
    var failAfterWrite = false

    func find(friend: Player?) async throws -> TurnSnapshot { snapshot }
    func rematch(_ id: String) async throws -> TurnSnapshot { snapshot }
    func ids() async throws -> [String] { [snapshot.id] }
    func fetch(_ id: String) async throws -> TurnSnapshot { snapshot }
    func accept(_ id: String) async throws -> TurnSnapshot {
        snapshot.invited = false
        return snapshot
    }

    func write(_ action: TurnWrite, data: Data, snapshot: TurnSnapshot) async throws {
        writes.append(action)
        self.snapshot.data = data
        switch action {
        case .save: break
        case .pass: self.snapshot.mine = false
        case .decline: self.snapshot.declined = true
        case .end: self.snapshot.ended = true
        }
        if failAfterWrite { throw URLError(.networkConnectionLost) }
    }
}

@MainActor
struct TurnTests {
    @Test func setupTurnAcceptanceAndRecoveryAfterLostCallback() async throws {
        let container = try MatchStore.open(inMemory: true)
        let store = MatchStore(container: container, scope: "host")
        let port = TestTurnPort()
        let host = Turns(me: challenger, store: store, transport: port)
        let (board, rank) = try await BoardLibrary.shared.prepare(.standard)
        let initial = try await host.create(friend: opponent, config: .standard, board: board, percentile: rank)
        #expect(port.writes == [.pass] && initial.phase == .waiting)
        #expect(!initial.canReview && initial.local == nil)

        port.snapshot.opponent = challenger
        port.snapshot.invited = true
        port.snapshot.mine = true
        let otherStore = MatchStore(container: container, scope: "guest")
        let guest = Turns(me: opponent, store: otherStore, transport: port)
        let invite = try await guest.refresh(initial.id)
        #expect(invite?.phase == .invited && invite?.opponentPlayed == false)
        try await guest.respond(initial.id, accept: true)
        var (match, received) = try await guest.claim(initial.id)
        #expect(match.record.plan == initial.plan && received.letters == board.letters)
        try match.record.begin()
        try otherStore.save(match)
        await #expect(throws: MatchError.self) { try await guest.claim(initial.id) }
        let finished = Performance(start: .now, elapsedMS: 60_000)
        try match.record.finish(finished)
        try otherStore.save(match)
        port.failAfterWrite = true
        await #expect(throws: URLError.self) { try await guest.refresh(initial.id) }
        #expect(try otherStore.summary(initial.id)?.phase == .submitting)
        port.failAfterWrite = false
        let pending = try await guest.refresh(initial.id)
        #expect(pending?.phase == .waiting && pending?.local == finished)
        _ = try await guest.refresh(initial.id)
        #expect(port.writes == [.pass, .save, .pass])

        port.snapshot.opponent = opponent
        port.snapshot.mine = true
        let reply = try await host.refresh(initial.id)
        #expect(reply?.rival == nil && reply?.canReview == false && reply?.opponentPlayed == true)
        var (mine, _) = try await host.claim(initial.id)
        try mine.record.begin()
        try mine.record.finish(Performance(start: .now, elapsedMS: 20_000, forfeited: true))
        try store.save(mine)
        let resolved = try await host.refresh(initial.id)
        #expect(resolved?.outcome == .loss && resolved?.rival == finished)
        #expect(port.writes.last == .end(.loss))
        port.snapshot.opponent = challenger
        port.snapshot.mine = false
        let victory = try await guest.refresh(initial.id)
        #expect(victory?.outcome == .win)
        #expect(try otherStore.records(active: false).count == 1)
    }

    @Test func declineAndPublicCommitment() async throws {
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: "guest")
        let port = TestTurnPort()
        let turns = Turns(me: challenger, store: store, transport: port)
        let (board, rank) = try await BoardLibrary.shared.prepare(.standard)
        let plan = MatchPlan(id: "friend", mode: .friend, config: .standard, board: board, percentile: rank)
        port.snapshot = TurnSnapshot(id: "friend", opponent: opponent, mine: true, invited: true, limit: 4096,
                                     data: try TurnState(plan: plan, host: opponent.id, guest: challenger.id).packed(limit: 4096))
        try await turns.respond("friend", accept: false)
        #expect(port.writes == [.decline])
        #expect(try store.summary("friend")?.phase == .declined)
        #expect(try store.summary("friend")?.outcome == nil)
        port.snapshot = TurnSnapshot(id: "public", mine: true, limit: 4096)
        let quick = try await turns.create(friend: nil, config: .standard, board: board, percentile: rank)
        #expect(quick.phase == .ready && !quick.canDecline && quick.plan.mode == .quick)
        await #expect(throws: MatchError.self) { try await turns.respond(quick.id, accept: false) }
        let elsewhere = try MatchStore(container: MatchStore.open(inMemory: true), scope: "another device")
        let secondDevice = Turns(me: challenger, store: elsewhere, transport: port)
        _ = try await turns.claim(quick.id)
        await #expect(throws: MatchError.self) { try await secondDevice.claim(quick.id) }
    }

    @Test func discardBadReplayButNotResults() async throws {
        let (board, rank) = try await BoardLibrary.shared.prepare(.standard)
        let plan = MatchPlan(mode: .quick, config: .standard, board: board, percentile: rank)
        var packet = TurnState(plan: plan, host: challenger.id, guest: nil)
        let score = Performance(start: .now, elapsedMS: 60_000)
        packet.rounds[challenger.id] = SharedRound(result: score)
        let exact = try packet.packed(limit: 8_192).count
        packet.rounds[challenger.id]?.tape = Data(repeating: 242, count: 12_000)
        let small = try MatchWire.decode(TurnState.self, from: packet.packed(limit: exact))
        #expect(small.rounds[challenger.id] == SharedRound(result: score))
        #expect(throws: MatchError.self) { try packet.packed(limit: 10) }
        let (filtered, _) = try await packet.validate(id: plan.id, me: opponent, opponent: challenger)
        #expect(filtered.rounds[challenger.id] == SharedRound(result: score))
        var tampered = score
        tampered.words.append(WordHit(word: "?", points: Int.max, ms: 10))
        packet.rounds[challenger.id] = SharedRound(result: tampered)
        await #expect(throws: MatchError.self) { try await packet.validate(id: plan.id, me: opponent, opponent: challenger) }
    }
}
