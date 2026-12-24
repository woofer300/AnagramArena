import Foundation
import SwiftUI
import Testing
@testable import AnagramArena

@MainActor
private struct ChallengePair {
    let a: FriendPort
    let b: FriendPort
    let host: Turns
    let guest: Turns

    init() throws {
        let service = FriendPort.Service()
        a = FriendPort(service)
        b = FriendPort(service, host: false)
        let container = try MatchStore.open(inMemory: true)
        host = Turns(me: challenger, store: MatchStore(container: container, scope: challenger.id), transport: a)
        guest = Turns(me: opponent, store: MatchStore(container: container, scope: opponent.id), transport: b)
    }

    func send(_ config: GameConfig = .standard) async throws -> String {
        let (board, rank) = try await BoardLibrary.shared.prepare(config)
        let record = try await host.create(friend: opponent, config: config, board: board, rank: rank)
        #expect(record.phase == .ready && !record.canDecline)
        return record.id
    }

    func accept(_ id: String) async throws {
        let invitation = try await guest.refresh(id)
        #expect(invitation?.phase == .invited && invitation?.canDecline == true)
        #expect(invitation?.local == nil && invitation?.rival == nil)
        try await guest.respond(id, accept: true)
        let ready = try #require(try guest.store.load(id))
        #expect(ready.record.phase == .ready && ready.record.canDecline)
        #expect(!ready.record.canReview && ready.record.rival == nil && ready.detail.rivalTape == nil)
        #expect(ready.record.plan == (try host.store.summary(id)?.plan))
    }

    func start(_ turns: Turns, _ id: String) async throws -> PlaySession {
        var (game, board) = try await turns.claim(id)
        #expect(game.record.rival == nil && game.detail.rivalTape == nil)
        let date = Date.now
        try game.record.begin(at: date)
        try turns.store.save(game)
        let plan = game.record.plan
        return PlaySession(board: board, seconds: plan.config.seconds, homes: plan.homes, date: date)
    }

    @discardableResult
    func finish(_ turns: Turns, _ id: String, _ session: PlaySession, forfeit: Bool = false) throws -> SavedMatch {
        var game = try #require(try turns.store.load(id))
        let deadline = try #require(session.round.deadline)
        if turns === host {
            let word = try #require(session.round.board.solutions.min())
            for letter in word {
                let tile = try #require(session.round.board.letters.indices.first {
                    session.round.board.letters[$0] == letter && !session.round.selection.contains($0)
                })
                let position = try #require(session.round.homes.firstIndex(of: tile))
                session.send(.tap(.bank(position)), at: deadline - .seconds(2))
            }
            session.send(.submit, at: deadline - .seconds(2))
        }
        if forfeit { session.send(.forfeit, at: deadline - .seconds(1)) }
        else { session.send(.shuffle, at: deadline) }
        try game.record.finish(session.recording.result)
        game.detail.localTape = session.recording.data
        try turns.store.save(game)
        #expect(game.record.phase == .submitting && game.record.rival == nil)
        return game
    }
}

@MainActor
struct IndependentTurnTests {
    @Test func hostCanSubmitAndLeaveBeforeAcceptance() async throws {
        let pair = try ChallengePair()
        let id = try await pair.send(GameConfig(size: 6, seconds: 37, pool: .top50))
        let second = try await pair.send()
        #expect(id != second && pair.a.service.matches.count == 2)
        await #expect(throws: MatchError.self) { try await pair.guest.claim(id) }
        let session = try await pair.start(pair.host, id)
        let local = try pair.finish(pair.host, id, session)
        let sent = try await pair.host.refresh(id)
        #expect(sent?.phase == .waiting && sent?.local == local.record.local && sent?.rival == nil)
        #expect(pair.a.service.matches[id]?.invited == true)
        pair.a.offline = true
        try await pair.accept(id)
        let other = try await pair.start(pair.guest, id)
        #expect(other.round.homes == session.round.homes)
        let reply = try pair.finish(pair.guest, id, other)
        let loss = try await pair.guest.refresh(id)
        #expect(loss?.outcome == .loss && loss?.rival == local.record.local)
        #expect(try pair.guest.store.load(id)?.detail.rivalTape == local.detail.localTape)
        pair.a.offline = false
        let win = try await pair.host.refresh(id)
        #expect(win?.outcome == .win && win?.rival == reply.record.local)
        #expect(try pair.host.store.load(id)?.detail.rivalTape == reply.detail.localTape)
        #expect(try pair.host.store.summary(second)?.phase == .ready)
    }

    @Test func guestCanSubmitAndLeaveBeforeTheHostStarts() async throws {
        let pair = try ChallengePair()
        let id = try await pair.send()
        try await pair.accept(id)
        let other = try await pair.start(pair.guest, id)
        let reply = try pair.finish(pair.guest, id, other, forfeit: true)
        pair.b.loseReply = true
        await #expect(throws: URLError.self) { try await pair.guest.refresh(id) }
        let waiting = try await pair.guest.refresh(id)
        #expect(waiting?.phase == .waiting && waiting?.local == reply.record.local)
        pair.b.offline = true
        let host = try await pair.host.refresh(id)
        #expect(host?.phase == .ready && host?.rival == nil && host?.canReview == false)
        let session = try await pair.start(pair.host, id)
        try pair.finish(pair.host, id, session)
        pair.a.loseReply = true
        await #expect(throws: URLError.self) { try await pair.host.refresh(id) }
        let local = try #require(try pair.host.store.load(id))
        #expect(local.record.outcome == nil && local.record.phase == .submitting)
        let confirmed = try await pair.host.refresh(id)
        #expect(confirmed?.outcome == .win)
        pair.b.offline = false
        let resolved = try await pair.guest.refresh(id)
        #expect(resolved?.outcome == .loss)
    }

    @Test func simultaneousFinishesAndDuplicateRefreshes() async throws {
        let pair = try ChallengePair()
        let id = try await pair.send()
        let host = try await pair.start(pair.host, id)
        try await pair.accept(id)
        let guest = try await pair.start(pair.guest, id)
        try pair.finish(pair.host, id, host, forfeit: true)
        try pair.finish(pair.guest, id, guest, forfeit: true)
        async let one = pair.host.refresh(id)
        async let two = pair.guest.refresh(id)
        async let again = pair.guest.refresh(id)
        _ = try await (one, two, again)
        try await pair.guest.refresh(id)
        try await pair.host.refresh(id)
        for player in [pair.host, pair.guest] {
            let game = try #require(try player.store.load(id))
            #expect(game.record.phase == .completed && game.record.outcome == nil)
            #expect(game.record.hasForfeit && game.detail.localTape != nil && game.detail.rivalTape != nil)
            let data = try await player.store.career()
            #expect(data.lifetime.games == 1 && data.competition().record.games == 0)
        }
    }

    @Test(arguments: [true, false])
    func onlyOnePhoneCanStartEachSeat(host: Bool) async throws {
        let pair = try ChallengePair()
        let id = try await pair.send()
        try await pair.accept(id)
        let phone = host ? pair.host : pair.guest
        let other = Turns(me: phone.me, store: MatchStore(container: phone.store.container, scope: "phone-2"),
                          transport: FriendPort(pair.a.service, host: host))
        try await other.refresh(id)
        async let first = try? phone.claim(id)
        async let second = try? other.claim(id)
        let (one, two) = await (first, second)
        #expect((one != nil) != (two != nil))
        let loser = one == nil ? phone : other
        let reserved = try await loser.refresh(id)
        #expect(reserved?.phase == .claimedElsewhere && reserved?.canDecline == false)
        await #expect(throws: MatchError.self) { try await loser.claim(id) }
        await #expect(throws: MatchError.self) { try await loser.respond(id, accept: false) }
    }

    @Test(arguments: [false, true])
    func declineKeepsPersonalRoundButNotAnOutcome(afterAcceptance: Bool) async throws {
        let pair = try ChallengePair()
        let id = try await pair.send()
        let session = try await pair.start(pair.host, id)
        let outbox = try pair.finish(pair.host, id, session)
        try await pair.host.refresh(id)
        try pair.host.store.toggleBookmark(id)
        if afterAcceptance {
            try await pair.accept(id)
            pair.b.loseReply = true
            await #expect(throws: URLError.self) { try await pair.guest.respond(id, accept: false) }
            try await pair.guest.refresh(id)
        } else {
            try await pair.guest.refresh(id)
            try await pair.guest.respond(id, accept: false)
        }
        try await pair.host.refresh(id)
        let game = try #require(try pair.host.store.load(id))
        #expect(game.record.phase == .declined && game.record.outcome == nil && game.record.bookmark)
        #expect(game.record.local == outbox.record.local && game.detail == outbox.detail)
        #expect(try game.checkedArchive(playerID: challenger.id) == game)
        #expect(try game.merging(server: outbox) == game && outbox.merging(server: game) == game)
        #expect(try pair.host.store.recent() == [game.record] && pair.guest.store.recent().isEmpty)
        let data = try await pair.host.store.career()
        #expect(data.lifetime.games == 1 && data.competition().record.games == 0)
        await #expect(throws: MatchError.self) { try await pair.host.claim(id) }
    }

    @Test func restartAfterAmbiguousInvitationClaimAndInterruptedPlay() async throws {
        let pair = try ChallengePair()
        pair.a.loseReply = true
        await #expect(throws: URLError.self) { try await pair.send() }
        let sending = try #require(try pair.host.store.records(active: true).first)
        #expect(sending.phase == .sending)
        let id = sending.id
        try await pair.host.refresh(id)
        pair.a.loseReply = true
        await #expect(throws: URLError.self) { try await pair.host.claim(id) }
        let sibling = Turns(me: challenger, store: MatchStore(container: pair.host.store.container, scope: "phone-2"),
                            transport: FriendPort(pair.a.service, host: true))
        let reserved = try await sibling.refresh(id)
        #expect(reserved?.phase == .claimedElsewhere && reserved?.opponent == opponent)
        await #expect(throws: MatchError.self) { try await sibling.claim(id) }
        _ = try await pair.start(pair.host, id)
        let store = MatchStore(container: pair.host.store.container, scope: challenger.id)
        try store.recoverUnfinished()
        let restarted = Turns(me: challenger, store: store, transport: pair.a)
        pair.a.offline = true
        await #expect(throws: URLError.self) { try await restarted.refresh(id) }
        pair.a.offline = false
        pair.a.loseReply = true
        await #expect(throws: URLError.self) { try await restarted.refresh(id) }
        #expect(try store.summary(id)?.phase == .submitting)
        let sent = try await restarted.refresh(id)
        let other = try await sibling.refresh(id)
        #expect(sent?.phase == .waiting && sent?.local?.forfeited == true && other?.local == sent?.local)
    }

    @Test(arguments: [false, true])
    func challengeScreens(large: Bool) async throws {
        let pair = try ChallengePair()
        let config = GameConfig(size: large ? 7 : 6)
        func arena(for turns: Turns) -> Arena {
            let arena = Arena()
            arena.store = turns.store
            arena.me = turns.me
            arena.center.updateAccount(turns.me)
            arena.turns = turns
            arena.reloadRows()
            return arena
        }
        func show<V: View>(_ view: V, in arena: Arena, _ name: String) async throws {
            arena.reloadRows()
            try await render(view.environment(arena), name: "Challenge \(name) \(large ? "large" : "compact")",
                             width: large ? 440 : 375, height: large ? 860 : 647)
        }

        let host = arena(for: pair.host)
        let guest = arena(for: pair.guest)
        let friend = Player(id: opponent.id, name: "The Longest Nickname In The Arena")
        let setup = Setup(mode: .friend, opponent: friend, config: config)
        try await show(SetupView(setup: setup), in: host, "setup")
        let id = try await pair.send(config)
        try await show(TurnView(id: id), in: host, "sent")
        try await pair.guest.refresh(id)
        try await show(TurnView(id: id), in: guest, "invitation")
        try await pair.accept(id)
        let another = try await pair.send(GameConfig(seconds: 30))
        try await pair.guest.refresh(another)
        try await show(HomeView(), in: guest, "home")
        #expect(guest.badge == 2)
        try await show(TurnView(id: id), in: guest, "accepted")
        let first = try await pair.start(pair.host, id)
        let second = try await pair.start(pair.guest, id)
        let sibling = Turns(me: opponent, store: MatchStore(container: pair.guest.store.container, scope: "other"),
                            transport: pair.b)
        try await sibling.refresh(id)
        let tablet = arena(for: sibling)
        #expect(tablet.badge == 0)
        try await show(TurnView(id: id), in: tablet, "reserved")

        let outbox = try pair.finish(pair.host, id, first)
        host.screen = .results(outbox, first.round.board)
        pair.a.offline = true
        await host.sync(id)
        #expect(host.matchNotes[id] != nil && host.badge == 1)
        try await show(ResultsView(match: outbox, board: first.round.board), in: host, "queued")
        try await show(HomeView(), in: host, "pending")
        try pair.finish(pair.guest, id, second)
        await guest.sync(id)
        let waiting = try #require(try pair.guest.store.load(id))
        #expect(waiting.record.phase == .waiting && waiting.record.rival == nil && guest.badge == 1)
        try await show(ResultsView(match: waiting, board: second.round.board), in: guest, "waiting")
        pair.a.offline = false
        await host.sync(id)
        guard case .results(let pending, let board) = host.screen else {
            Issue.record("Refreshing dismissed the player's results"); return
        }
        #expect(host.matchNotes[id] == nil && pending.record.phase == .completed)
        await guest.sync(id)
        await host.sync(id)
        let complete = try #require(try pair.host.store.load(id))
        #expect(complete.record.outcome == .win)
        try await show(ResultsView(match: complete, board: board), in: host, "completed")

        let third = try await pair.start(pair.host, another)
        try pair.finish(pair.host, another, third)
        try await pair.guest.respond(another, accept: false)
        await host.sync(another)
        let declined = try #require(try pair.host.store.load(another))
        try await show(ResultsView(match: declined, board: third.round.board), in: host, "declined")
        host.careerPage = .history
        try await show(CareerView(), in: host, "history")
        #expect(try pair.host.store.recent().count == 2)
    }
}
