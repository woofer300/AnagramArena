#if ARENA_INTEGRATION
import Foundation
import Testing
@testable import AnagramArena

/// The local Miniflare test provides fresh, test-only Apple authorizations.
/// No real Apple account, device token, or persistent app store is involved.
@MainActor
struct WorkerTests {
    private let environment = ProcessInfo.processInfo.environment

    private func signIn(_ variable: String, name: String) async throws -> (Player, ArenaAPI) {
        let url = try #require(URL(string: environment["ARENA_WORKER_URL"] ?? ""))
        try #require(url.host == "127.0.0.1")
        let data = Data(try #require(environment[variable]).utf8)
        let body = try JSONDecoder().decode([String: String].self, from: data)
        let service = ArenaAPI(root: url)
        let login: LoginResponse = try await service.call("auth/apple", method: "POST", body: body)
        let api = service.authenticated(login.token)
        let player: Player = try await api.call("me", method: "PATCH", body: ["name": name])
        #expect(player.id == login.player.id && player.name == name)
        return (player, api)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(9)
        while !condition() && ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(30))
        }
        try #require(condition())
    }

    @Test func twoPlayers() async throws {
        let (a, left) = try await signIn("ARENA_HOST", name: "native_host")
        let (b, right) = try await signIn("ARENA_GUEST", name: "native_guest")
        let found: [Player] = try await left.call("players", query: [.init(name: "q", value: "native_")])
        #expect(found == [b])
        let link: [String: String] = try await left.call("friend-link", method: "POST")
        let token = try #require(link["token"])
        #expect(try await FriendLink.resolve(token, using: right) == a)
        let beforeRequest: Contacts = try await right.call("friends")
        #expect(beforeRequest == Contacts())
        try await left.change("friends/\(b.id)")
        let inbox: Contacts = try await right.call("friends")
        #expect(inbox.received == [a])
        try await right.change("friends/\(a.id)/accept")

        let container = try MatchStore.open(inMemory: true)
        let host = Turns(me: a, store: MatchStore(container: container, scope: a.id), transport: MatchAPI(api: left))
        let guest = Turns(me: b, store: MatchStore(container: container, scope: b.id), transport: MatchAPI(api: right))
        let config = GameConfig(size: 6, seconds: 8, pool: .top50)
        let (board, rank) = try await BoardLibrary.shared.prepare(config)

        func finish(_ game: SavedMatch, forfeit: Bool) throws -> SavedMatch {
            var saved = game
            let start = ContinuousClock.now
            let session = PlaySession(board: board, seconds: config.seconds, at: start, homes: game.record.plan.homes)
            try saved.record.begin(at: session.recording.result.start)
            if forfeit { session.send(.forfeit, at: start + .milliseconds(100)) }
            else { session.send(.shuffle, at: start + .seconds(config.seconds)) }
            try saved.record.finish(session.recording.result)
            saved.detail.localTape = session.recording.data
            return saved
        }

        let id = try await host.create(friend: b, config: config, board: board, rank: rank).id
        let first = try finish(try await host.claim(id).0, forfeit: false)
        try host.store.save(first)
        #expect(try await host.refresh(id)?.phase == .waiting)
        let invite = try #require(try await guest.refresh(id))
        #expect(invite.phase == .invited && invite.rival == nil)
        try await guest.respond(id, accept: true)
        let second = try finish(try await guest.claim(id).0, forfeit: true)
        try guest.store.save(second)
        #expect(try await guest.refresh(id)?.outcome == .loss)
        #expect(try await host.refresh(id)?.outcome == .win)
        let complete = try #require(try host.store.load(id))
        #expect(complete.detail.rivalTape == second.detail.localTape)
        let history = HistoryService(api: left, player: a.id)
        let owner = CloudOwner(account: a.id, player: a.id)
        _ = try await history.save([.game(complete)], for: owner)
        #expect(try await history.changes(for: owner, since: nil).items == [.game(complete)])

        let live = try await host.create(friend: b, config: config, board: board, rank: rank, live: true)
        let mine = try await host.claim(live.id).0
        try await guest.refresh(live.id)
        try await guest.respond(live.id, accept: true)
        let theirs = try await guest.claim(live.id).0
        let one = LiveRoom(me: a, friend: b, plan: live.plan, board: board)
        let two = LiveRoom(me: b, friend: a)
        defer { one.cancel(); two.cancel() }
        var finalA: SavedMatch?, finalB: SavedMatch?
        one.start = { match, _, _ in match.record.plan == mine.record.plan }
        two.start = { match, _, _ in match.record.plan == theirs.record.plan }
        one.persist = { finalA = $0 }
        two.persist = { finalB = $0 }
        one.connect(try LiveSocket(api: left, id: live.id, attempt: #require(mine.record.claimID)))
        two.connect(try LiveSocket(api: right, id: live.id, attempt: #require(theirs.record.claimID)))
        try await waitFor { one.phase == .ready && two.phase == .ready }
        one.confirmReady()
        two.confirmReady()
        try await waitFor { one.phase == .playing && two.phase == .playing }
        try await Task.sleep(for: .milliseconds(1200))
        #expect(!one.reconnecting && !two.reconnecting)
        one.update(score: board.points[config.size], count: 1)
        try await waitFor { two.progress.count == 1 }
        one.finish(try finish(mine, forfeit: true))
        two.finish(try finish(theirs, forfeit: true))
        try await waitFor { finalA?.record.phase == .completed && finalB?.record.phase == .completed }
        #expect(finalA?.detail.rivalTape == finalB?.detail.localTape)
        #expect(try await host.transport.fetch(live.id).rival?.result == finalB?.record.local)
    }
}
#endif
