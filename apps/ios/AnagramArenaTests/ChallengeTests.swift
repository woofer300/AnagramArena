import Foundation
import Testing
@testable import AnagramArena

/// Exercise two actual SwiftData clients against a shared service. Simulated
/// lost replies happen after commit, so the app must not start a new attempt.
@MainActor
final class FriendPort: MatchTransport {
    struct Game {
        let plan: MatchPlan
        var invited: Bool
        var declined = false
        var attempts: [String: UUID] = [:]
        var rounds: [String: SharedRound] = [:]
    }

    final class Service {
        var matches: [String: Game] = [:]
    }

    let service: Service
    let me: Player
    var offline = false
    var loseReply = false
    var submissions = 0
    var listed = true
    var other: Player { me == challenger ? opponent : challenger }

    init(_ service: Service = Service(), host: Bool = true) {
        self.service = service
        me = host ? challenger : opponent
    }

    private func read(_ id: String) throws -> Game {
        guard !offline else { throw URLError(.notConnectedToInternet) }
        guard let game = service.matches[id] else { throw MatchError.unavailable }
        return game
    }

    private func save(_ game: Game) async throws -> MatchState {
        service.matches[game.plan.id] = game
        if loseReply { loseReply = false; throw URLError(.networkConnectionLost) }
        return try await fetch(game.plan.id)
    }

    func create(plan: MatchPlan, opponentID: String?, rematchID: String?) async throws -> MatchState {
        guard !offline else { throw URLError(.notConnectedToInternet) }
        if service.matches[plan.id] != nil { return try await fetch(plan.id) }
        return try await save(Game(plan: plan, invited: opponentID != nil))
    }

    func changes(after: Int) async throws -> MatchChanges {
        MatchChanges(ids: listed ? Array(service.matches.keys) : [], cursor: after)
    }

    func fetch(_ id: String) async throws -> MatchState {
        let game = try read(id)
        let done = game.rounds.count == 2
        return MatchState(plan: game.plan, hostID: challenger.id, opponent: other,
                          invited: me == opponent && game.invited, declined: game.declined,
                          attempt: game.attempts[me.id], local: game.rounds[me.id],
                          rival: done ? game.rounds[other.id] : nil, completed: done ? 1_800_000_000_000 : nil)
    }

    func respond(_ id: String, accept: Bool) async throws -> MatchState {
        var game = try read(id)
        guard (me == opponent && game.attempts[me.id] == nil) || (!accept && game.plan.mode == .live)
        else { throw MatchError.invalid }
        game.invited = false
        game.declined = !accept
        return try await save(game)
    }

    func start(_ id: String, attempt: UUID) async throws -> MatchState {
        var game = try read(id)
        guard !game.declined, me == challenger || !game.invited,
              game.attempts[me.id] == nil || game.attempts[me.id] == attempt else { throw MatchError.alreadyPlayed }
        game.attempts[me.id] = attempt
        return try await save(game)
    }

    func submit(_ id: String, attempt: UUID, round: SharedRound) async throws -> MatchState {
        var game = try read(id)
        guard game.attempts[me.id] == attempt, game.rounds[me.id] == nil else { throw MatchError.invalid }
        submissions += 1
        game.rounds[me.id] = round
        return try await save(game)
    }
}

@MainActor
struct ChallengeTests {
    @Test func leavingReservedLobbyOfflineClosesBothSeatsOnReconnect() async throws {
        let service = FriendPort()
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: challenger.id)
        let turns = Turns(me: challenger, store: store, transport: service)
        let (board, rank) = try await BoardLibrary.shared.prepare(.standard)
        let id = try await turns.create(friend: opponent, config: .standard, board: board, rank: rank, live: true).id
        _ = try await turns.claim(id)
        service.offline = true
        try turns.abandonLobby(id)
        await #expect(throws: URLError.self) { try await turns.refresh(id) }
        #expect(try store.summary(id)?.phase == .declining)
        service.offline = false
        #expect(try await turns.refresh(id)?.phase == .declined)
        #expect(try await FriendPort(service.service, host: false).fetch(id).declined)
        #expect(try store.recent().isEmpty)
    }

    @Test func lostSocketFinalRecoversThePairWithoutStartingAnotherRound() async throws {
        let service = FriendPort()
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: challenger.id)
        let turns = Turns(me: challenger, store: store, transport: service)
        let (board, rank) = try await BoardLibrary.shared.prepare(.standard)
        let id = try await turns.create(friend: opponent, config: .standard, board: board, rank: rank, live: true).id
        var (match, _) = try await turns.claim(id)
        let own = Performance(start: .now, elapsedMS: 60_000)
        try match.record.begin(at: own.start)
        try match.record.finish(own)
        match.record.phase = .interrupted
        try store.save(match)
        try store.toggleBookmark(id)
        service.service.matches[id]?.rounds[challenger.id] = SharedRound(result: own)
        #expect(try await turns.refresh(id)?.phase == .interrupted)
        await #expect(throws: MatchError.self) { try await turns.claim(id) }
        service.service.matches[id]?.rounds[opponent.id] = SharedRound(result: Performance(start: .now, forfeited: true))
        let resolved = try #require(try await turns.refresh(id))
        #expect(resolved.outcome == .win && resolved.bookmark && resolved.local == own)
        #expect(try store.recent().count == 1 && service.submissions == 0)
    }

    @Test func rejectsSpoofedOwnerOrRivalBeforeLocalFinish() async throws {
        let (board, rank) = try await BoardLibrary.shared.prepare(.standard)
        let plan = MatchPlan(mode: .friend, config: .standard, board: board, rank: rank)
        var state = MatchState(plan: plan, hostID: opponent.id, opponent: opponent, invited: true)
        _ = try await state.validated(id: plan.id, me: challenger)
        await #expect(throws: MatchError.self) { try await state.validated(id: "different", me: challenger) }
        await #expect(throws: MatchError.self) { try await state.validated(id: plan.id, me: opponent) }
        state.rival = SharedRound(result: Performance(start: .now, elapsedMS: 60_000))
        await #expect(throws: MatchError.self) { try await state.validated(id: plan.id, me: challenger) }
    }

    @Test func linksAndPushesCannotRedirectToAnArbitraryHostOrPath() throws {
        let site = try #require(FriendLink.site)
        let token = String(repeating: "Z", count: 43)
        #expect(FriendLink.token(in: try #require(URL(string: site.absoluteString + "#" + token))) == token)
        #expect(FriendLink.token(in: try #require(URL(string: "https://other.example/invite/#" + token))) == nil)
        #expect(FriendLink.token(in: site) == nil)
        #expect(PushRoute(["owner": "p1", "kind": "live", "matchID": "../me"]) == nil)
        #expect(PushRoute(["owner": "p1", "kind": "request"])?.owner == "p1")
    }
}
