import Foundation
import SwiftUI
import Testing
@testable import AnagramArena

@MainActor
private final class TestTurnPort: TurnTransport {
    var snapshot = TurnSnapshot(id: "test-ID", opponent: opponent, mine: true, limit: 65_536)
    var writes: [TurnWrite] = []
    var failAfterWrite = false
    var listed = true
    var onWrite: ((TurnWrite) throws -> Void)?

    func find(friend: Player?) async throws -> TurnSnapshot { snapshot }
    func rematch(_ id: String) async throws -> TurnSnapshot { snapshot }
    func ids() async throws -> [String] { listed ? [snapshot.id] : [] }
    func fetch(_ id: String) async throws -> TurnSnapshot { snapshot }
    func accept(_ id: String) async throws -> TurnSnapshot {
        snapshot.invited = false
        return snapshot
    }

    func write(_ action: TurnWrite, data: Data, snapshot: TurnSnapshot) async throws {
        writes.append(action)
        try onWrite?(action)
        self.snapshot.data = data
        switch action {
        case .save: break
        case .pass, .passResult: self.snapshot.mine = false
        case .decline: self.snapshot.declined = true
        case .end: self.snapshot.ended = true
        }
        if failAfterWrite { throw URLError(.networkConnectionLost) }
    }
}

@MainActor
struct TurnTests {
    // Resume a V1 invitation that was queued by an older build before the
    // first pass. New friend requests must never silently select that path.
    private func legacyInvitation(_ turns: Turns, config: GameConfig, board: Board,
                                  rank: Double) async throws -> MatchRecord {
        let plan = MatchPlan(id: "test-ID", mode: .friend, config: config, board: board, percentile: rank)
        var record = MatchRecord(plan: plan, me: turns.me, opponent: opponent, phase: .sending)
        record.hostID = turns.me.id
        try turns.store.save(SavedMatch(record: record, detail: MatchDetail(solutions: board.solutions)))
        let first = try await turns.refresh(plan.id)
        return try #require(first)
    }

    @Test(arguments: [Quality.rich, .oldRich])
    func setupTurnAcceptanceAndRecoveryAfterLostCallback(minimum: Quality) async throws {
        let container = try MatchStore.open(inMemory: true)
        let store = MatchStore(container: container, scope: "host")
        let port = TestTurnPort()
        let host = Turns(me: challenger, store: store, transport: port)
        let config = GameConfig(minimum: minimum)
        let (board, rank) = try await BoardLibrary.shared.prepare(config)
        let initial = try await legacyInvitation(host, config: config, board: board, rank: rank)
        #expect(port.writes == [.pass] && initial.phase == .waiting)
        #expect(!initial.canReview && initial.local == nil)

        port.snapshot.opponent = Player(id: "other-device", name: challenger.name)
        port.snapshot.localSeat = 1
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
        let beforePass = port.snapshot
        port.failAfterWrite = true
        await #expect(throws: URLError.self) { try await guest.refresh(initial.id) }
        #expect(try otherStore.summary(initial.id)?.phase == .submitting)
        port.failAfterWrite = false
        let pending = try await guest.refresh(initial.id)
        #expect(pending?.phase == .waiting && pending?.local == finished)
        let delivered = port.snapshot
        port.snapshot = beforePass
        let stale = try await guest.refresh(initial.id)
        #expect(stale?.phase == .waiting)
        #expect(port.writes == [.pass, .save, .pass])
        port.snapshot = delivered

        port.snapshot.opponent = opponent
        port.snapshot.localSeat = 0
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
        port.snapshot.opponent = Player(id: "other-device", name: challenger.name)
        port.snapshot.localSeat = 1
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
        var (claimed, _) = try await turns.claim(quick.id)
        await #expect(throws: MatchError.self) { try await secondDevice.claim(quick.id) }
        let reserved = try #require(try elsewhere.summary(quick.id))
        #expect(reserved.phase == .claimedElsewhere && !reserved.canReview && !reserved.canDecline)
        let arena = Arena()
        arena.me = challenger
        arena.store = elsewhere
        arena.turns = secondDevice
        arena.reloadRows()
        #expect(arena.activeMatches == [reserved] && arena.badge == 0)
        try await render(TurnView(id: quick.id).environment(arena), name: "Reserved turn")
        let result = Performance(start: .now, elapsedMS: 60_000)
        try claimed.record.begin(at: result.start)
        try claimed.record.finish(result)
        try store.save(claimed)
        arena.store = store
        arena.turns = turns
        arena.reloadRows()
        try await render(HomeView().environment(arena), name: "Public submission pending")
        try await turns.refresh(quick.id)
        let synced = try await secondDevice.refresh(quick.id)
        #expect(synced?.phase == .waiting && synced?.local == result && synced?.rival == nil)
    }

    @Test func concurrentRefreshPreservesCloudTapeAndBookmarkDuringPass() async throws {
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: challenger.id)
        let port = TestTurnPort()
        let turns = Turns(me: challenger, store: store, transport: port)
        let (board, rank) = try await BoardLibrary.shared.prepare(.standard)
        let initial = try await turns.create(friend: nil, config: .standard, board: board, percentile: rank)
        var (game, _) = try await turns.claim(initial.id)
        let origin = ContinuousClock.now
        let date = Date.now
        let session = PlaySession(board: board, seconds: 60, at: origin, homes: initial.plan.homes, date: date)
        session.send(.shuffle, at: origin + .seconds(1))
        session.send(.forfeit, at: origin + .seconds(15))
        try game.record.begin(at: date)
        try game.record.finish(session.recording.result)
        try store.save(game)
        game.detail.localTape = session.recording.data
        game.record.bookmark = true
        game.record.bookmarkDate = .now
        port.onWrite = { action in
            #expect(action == .pass)
            _ = try store.incorporate(game)
        }
        async let first = turns.refresh(initial.id)
        async let second = turns.refresh(initial.id)
        let results = try await [first, second]
        #expect(results.allSatisfy { $0?.phase == .waiting && $0?.bookmark == true })
        #expect(try store.load(initial.id)?.detail.localTape == session.recording.data)
        #expect(port.writes == [.save, .save, .pass])
    }

    @Test(arguments: [Quality.rich, .oldExceptional])
    func publicSeatsSurviveDifferentIdentifiersAndAnUnlistedOutbox(minimum: Quality) async throws {
        let container = try MatchStore.open(inMemory: true)
        let a = MatchStore(container: container, scope: challenger.id)
        let b = MatchStore(container: container, scope: opponent.id)
        let port = TestTurnPort()
        port.snapshot = TurnSnapshot(id: "public", mine: true, limit: 16_384, localSeat: 1)
        let host = Turns(me: challenger, store: a, transport: port)
        let guest = Turns(me: opponent, store: b, transport: port)
        let (board, rank) = try await BoardLibrary.shared.prepare(.standard)
        let initial = try await host.create(friend: nil, config: GameConfig(minimum: minimum), board: board, percentile: rank)
        #expect(initial.plan.config.minimum == minimum)
        var (mine, _) = try await host.claim(initial.id)
        let duplicate = mine
        try mine.record.begin()
        try a.save(mine)
        var restarted = duplicate
        try restarted.record.begin(at: .now.addingTimeInterval(1))
        #expect(throws: MatchError.self) { try a.save(restarted) }
        try a.recoverUnfinished()
        port.listed = false
        let arena = Arena()
        arena.me = challenger
        arena.store = a
        arena.turns = host
        await arena.sync()
        #expect(try a.summary(initial.id)?.phase == .waiting)
        let bytes = try #require(port.snapshot.data)
        let state = try MatchWire.decode(TurnState.self, from: bytes)
        #expect(state.host == "1" && state.rounds["1"]?.result.forfeited == true)
        #expect(state.rounds[challenger.id] == nil)
        #expect(throws: MatchError.self) { try state.localized(local: opponent.id, opponent: nil, index: 0) }

        port.snapshot.mine = true
        port.snapshot.localSeat = 0
        port.snapshot.opponent = Player(id: "only-visible-to-guest", name: challenger.name)
        let joined = try await guest.create(friend: nil, config: .standard, board: board, percentile: rank)
        #expect(joined.plan == initial.plan && joined.phase == .ready && joined.opponentPlayed == true)
        #expect(!joined.canReview && joined.rival == nil && !joined.canDecline)
        var (theirs, _) = try await guest.claim(initial.id)
        let result = Performance(start: .now, elapsedMS: 60_000)
        try theirs.record.begin(at: result.start)
        try theirs.record.finish(result)
        try b.save(theirs)
        let won = try await guest.refresh(initial.id)
        #expect(won?.outcome == .win && won?.rival?.forfeited == true)
        port.snapshot.mine = false
        port.snapshot.localSeat = 1
        port.snapshot.opponent = Player(id: "only-visible-to-host", name: opponent.name)
        let lost = try await host.refresh(initial.id)
        #expect(lost?.outcome == .loss && lost?.rival == result)
        #expect(port.writes == [.save, .save, .pass, .save, .end(.win)])
        #expect(try a.records(active: false).count == 1 && b.records(active: false).count == 1)
    }

    @Test func declineWithoutPayloadAndOutOfTurnResults() async throws {
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: challenger.id)
        let port = TestTurnPort()
        let host = Turns(me: challenger, store: store, transport: port)
        let (board, rank) = try await BoardLibrary.shared.prepare(.standard)
        let invitation = try await legacyInvitation(host, config: .standard, board: board, rank: rank)
        port.snapshot.mine = true
        await #expect(throws: MatchError.self) { try await host.claim(invitation.id) }
        var fake = TurnState(plan: invitation.plan, host: challenger.id, guest: opponent.id)
        fake.rounds[challenger.id] = SharedRound(result: Performance(start: .now, elapsedMS: 60_000))
        port.snapshot.data = try fake.packed(limit: port.snapshot.limit)
        await #expect(throws: MatchError.self) { try await host.refresh(invitation.id) }
        port.snapshot.data = nil
        port.snapshot.declined = true
        let declined = try await host.refresh(invitation.id)
        #expect(declined?.phase == .declined && declined?.canReview == false)
        #expect(try store.records(active: true).isEmpty)
        let career = try await store.career()
        #expect(career.games.isEmpty && career.competition().record.games == 0)
    }

    @Test func notificationOpensOnlyTheIntendedOwnersPreview() async throws {
        let arena = Arena()
        arena.screen = .menu
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: challenger.id)
        arena.store = store
        arena.me = challenger
        let port = TestTurnPort()
        let turns = Turns(me: challenger, store: store, transport: port)
        arena.turns = turns
        let (board, rank) = try await BoardLibrary.shared.prepare(.standard)
        let initial = try await turns.create(friend: nil, config: .standard, board: board, percentile: rank)
        arena.pendingRoute = (challenger.id, initial.id)
        await arena.sync(initial.id)
        guard case .menu = arena.screen else { Issue.record("Routed in background"); return }
        arena.foreground = true
        arena.pendingRoute = (opponent.id, initial.id)
        arena.routeIfPossible()
        guard case .menu = arena.screen else { Issue.record("Routed the wrong account"); return }
        arena.pendingRoute = (challenger.id, initial.id)
        arena.routeIfPossible()
        guard case .turn(let id) = arena.screen else { Issue.record("Expected a turn preview"); return }
        #expect(id == initial.id && arena.pendingRoute == nil && arena.current == nil)
        #expect(try store.summary(id)?.started == nil && port.writes == [.save])
    }

    @Test func authenticationKeepsTheLessonButOpeningANotificationShowsTheTurn() throws {
        let defaults = try #require(UserDefaults(suiteName: "ArenaTests.\(UUID().uuidString)"))
        let arena = Arena(localDefaults: defaults)
        arena.store = try MatchStore(container: MatchStore.open(inMemory: true), scope: Player.guest.id)
        arena.accountChanged(challenger)
        guard case .tutorial(welcome: true) = arena.screen else {
            Issue.record("Sign-in dismissed the welcome screen"); return
        }
        arena.screen = .tutorial(welcome: false)
        arena.accountChanged(nil)
        arena.accountChanged(challenger)
        let store = try #require(arena.store)
        let invitation = testMatch(phase: .invited)
        try store.save(invitation)
        arena.foreground = true
        arena.routeIfPossible()
        guard case .tutorial(welcome: false) = arena.screen else {
            Issue.record("A passive refresh reset the lesson"); return
        }
        arena.pendingRoute = (challenger.id, invitation.record.id)
        arena.routeIfPossible()
        guard case .turn(let id) = arena.screen else {
            Issue.record("First launch blocked the notification"); return
        }
        #expect(id == invitation.record.id && arena.pendingRoute == nil && arena.current == nil)
        #expect(try store.load(id) == invitation)
        guard case .tutorial(welcome: true) = Arena(localDefaults: defaults).screen else {
            Issue.record("An incomplete tutorial was marked complete"); return
        }
    }

    @Test func separateChallengesAndPrivateWaitingResults() async throws {
        let arena = Arena()
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: challenger.id)
        let port = TestTurnPort()
        let turns = Turns(me: challenger, store: store, transport: port)
        arena.me = challenger
        arena.store = store
        arena.turns = turns
        let (board, rank) = try await BoardLibrary.shared.prepare(.standard)
        var accepted: TurnSnapshot?
        for id in ["played", "accepted", "invited"] {
            let plan = MatchPlan(id: id, mode: .friend, config: .standard, board: board, percentile: rank)
            let packet = TurnState(plan: plan, host: opponent.id, guest: challenger.id)
            port.snapshot = TurnSnapshot(id: id, opponent: opponent, mine: true, invited: true,
                                         limit: 65_536, data: try packet.packed(limit: 65_536))
            try await turns.refresh(id)
            if id == "invited" { continue }
            try await turns.respond(id, accept: true)
            if id == "accepted" {
                accepted = port.snapshot
                continue
            }
            var (match, _) = try await turns.claim(id)
            let date = Date.now
            let start = ContinuousClock.now
            let session = PlaySession(board: board, seconds: 60, at: start, homes: plan.homes, date: date)
            session.send(.shuffle, at: start + .seconds(60))
            try match.record.begin(at: date)
            try match.record.finish(session.recording.result)
            match.detail.localTape = session.recording.data
            try store.save(match)
            try await turns.refresh(id)
        }
        arena.reloadRows()
        #expect(arena.activeMatches.count == 3 && arena.badge == 2)
        let waiting = try #require(try store.load("played"))
        #expect(waiting.record.phase == .waiting && waiting.record.canReview && waiting.record.rival == nil)
        #expect(try store.summary("accepted")?.phase == .ready && store.summary("accepted")?.canDecline == true)
        #expect(try store.summary("invited")?.canReview == false)
        try await render(HomeView().environment(arena), name: "Active games", width: 440, height: 860)
        try await render(TurnView(id: "invited").environment(arena), name: "Friend invitation")
        try await render(TurnView(id: "accepted").environment(arena), name: "Turn preview")
        try await render(ResultsView(match: waiting, board: board).environment(arena), name: "Waiting results")
        await #expect(throws: MatchError.self) { try await turns.respond("accepted", accept: false) }
        #expect(try store.summary("invited")?.phase == .invited)
        port.snapshot = try #require(accepted)
        try await turns.respond("accepted", accept: false)
        #expect(try store.summary("accepted")?.outcome == nil && store.summary("accepted")?.phase == .declined)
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
        let result = try JSONSerialization.jsonObject(with: JSONEncoder().encode(score))
        let damaged = try JSONSerialization.data(withJSONObject: ["result": result, "tape": "not base64!"])
        #expect(try JSONDecoder().decode(SharedRound.self, from: damaged) == SharedRound(result: score))
        var tampered = score
        tampered.words.append(WordHit(word: "?", points: Int.max, ms: 10))
        packet.rounds[challenger.id] = SharedRound(result: tampered)
        await #expect(throws: MatchError.self) { try await packet.validate(id: plan.id, me: opponent, opponent: challenger) }
    }

    @Test func completedTurnSurvivesAReplayFormatChange() async throws {
        let store = MatchStore(container: try MatchStore.open(inMemory: true), scope: challenger.id)
        let port = TestTurnPort()
        let turns = Turns(me: challenger, store: store, transport: port)
        let (board, rank) = try await BoardLibrary.shared.prepare(.standard)
        var plan = MatchPlan(id: port.snapshot.id, mode: .quick, config: .standard, board: board, percentile: rank)
        plan.versions.replay += 1
        var state = TurnState(plan: plan, host: challenger.id, guest: nil)
        await #expect(throws: MatchError.self) { try await state.validate(id: plan.id, me: challenger, opponent: opponent) }

        let result = Performance(start: .now, elapsedMS: 60_000)
        let other = Performance(start: .now, elapsedMS: 10_000, forfeited: true)
        state.rounds[challenger.id] = SharedRound(result: result, tape: Data([2]))
        state.rounds[opponent.id] = SharedRound(result: other, tape: Data([2]))
        port.snapshot.data = try state.packed(limit: port.snapshot.limit)
        port.snapshot.ended = true
        try await turns.refresh(plan.id)
        let saved = try #require(try store.load(plan.id))
        #expect(saved.record.local == result && saved.record.rival == other && saved.record.outcome == .win)
        #expect(saved.detail.localTape == nil && saved.detail.rivalTape == nil)
        #expect(saved.detail.solutions == board.solutions && port.writes.isEmpty)
    }
}
