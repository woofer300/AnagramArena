import Foundation
import SwiftUI
import Testing
@testable import AnagramArena

/// A shared Game Center with independent device connections. The server
/// stores the first seat's perspective and no out-of-turn writes are allowed.
@MainActor
private final class FriendPort: TurnTransport {
    final class Service {
        var matches: [String: TurnSnapshot] = [:]
    }

    let service: Service
    let host: Bool
    var writes: [TurnWrite] = []
    var offline = false
    var listed = true
    var loseReply: TurnWrite?
    var failBeforeWrite: TurnWrite?

    init(_ service: Service, host: Bool) {
        self.service = service
        self.host = host
    }

    func find(friend: Player?) async throws -> TurnSnapshot {
        guard host, friend == opponent, !offline else { throw MatchError.invalid }
        let match = TurnSnapshot(id: UUID().uuidString, mine: true, limit: 65_536)
        service.matches[match.id] = match
        return match
    }

    func rematch(_ id: String) async throws -> TurnSnapshot { throw MatchError.invalid }
    func ids() async throws -> [String] { listed ? Array(service.matches.keys) : [] }

    func fetch(_ id: String) async throws -> TurnSnapshot {
        guard !offline else { throw URLError(.notConnectedToInternet) }
        guard var value = service.matches[id] else { throw MatchError.unavailable }
        value.opponent = host ? (value.invited ? nil : opponent) : challenger
        value.invited = !host && value.invited
        value.mine = !value.ended && host == value.mine
        value.localSeat = host ? 0 : 1
        return value
    }

    func accept(_ id: String) async throws -> TurnSnapshot {
        guard try await fetch(id).invited else { throw MatchError.invalid }
        service.matches[id]?.invited = false
        return try await fetch(id)
    }

    func write(_ action: TurnWrite, data: Data, snapshot: TurnSnapshot) async throws {
        let id = snapshot.id
        let now = try await fetch(id)
        guard var match = service.matches[id], now.mine, !now.ended,
              !now.invited || action == .decline, data.count <= now.limit else { throw MatchError.invalid }
        if failBeforeWrite == action {
            failBeforeWrite = nil
            throw URLError(.notConnectedToInternet)
        }
        switch action {
        case .pass:
            guard host, match.data == nil else { throw MatchError.invalid }
            match.invited = true
            match.mine = false
        case .passResult:
            guard !host else { throw MatchError.invalid }
            match.mine = true
        case .save: break
        case .end: match.ended = true
        case .decline:
            match.declined = now.invited
            match.ended = true
            match.invited = false
        }
        match.data = match.declined ? nil : data
        service.matches[id] = match
        writes.append(action)
        if loseReply == action { loseReply = nil; throw URLError(.networkConnectionLost) }
    }
}

@MainActor
private struct ChallengePair {
    let a: FriendPort
    let b: FriendPort
    let alice: TestChallengeCloud
    let bob: TestChallengeCloud
    let host: Turns
    let guest: Turns

    init() throws {
        let service = FriendPort.Service()
        let cloud = TestChallengeCloud.Database()
        a = FriendPort(service, host: true)
        b = FriendPort(service, host: false)
        alice = TestChallengeCloud(cloud, owner: "alice")
        bob = TestChallengeCloud(cloud, owner: "bob")
        let container = try MatchStore.open(inMemory: true)
        host = Turns(me: challenger, store: MatchStore(container: container, scope: challenger.id),
                     transport: a, challenges: alice)
        guest = Turns(me: opponent, store: MatchStore(container: container, scope: opponent.id),
                      transport: b, challenges: bob)
    }

    func send(_ config: GameConfig = .standard) async throws -> String {
        let (board, rank) = try await BoardLibrary.shared.prepare(config)
        let record = try await host.create(friend: opponent, config: config, board: board, percentile: rank)
        #expect(record.phase == .ready && !record.canDecline && record.challenge != nil)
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
        let id = try await pair.send(GameConfig(size: 6, seconds: 37, minimum: .elite))
        let second = try await pair.send()
        #expect(id != second && pair.a.writes == [.pass, .pass])
        let wire = try MatchWire.decode(TurnState.self, from: #require(pair.a.service.matches[id]?.data))
        #expect(wire.seatFormat == 2 && wire.host == "0" && wire.guest == "1" && wire.rounds.isEmpty)
        #expect(wire.challenge != (try pair.host.store.summary(second)?.challenge))
        await #expect(throws: MatchError.self) { try await pair.guest.claim(id) }
        let session = try await pair.start(pair.host, id)
        let local = try pair.finish(pair.host, id, session)
        let sent = try await pair.host.refresh(id)
        #expect(sent?.phase == .waiting && sent?.local == local.record.local && sent?.rival == nil)
        #expect(pair.a.writes == [.pass, .pass] && pair.a.service.matches[id]?.invited == true)
        pair.alice.offline = true
        pair.a.offline = true
        try await pair.accept(id)
        let other = try await pair.start(pair.guest, id)
        #expect(other.round.homes == session.round.homes)
        let reply = try pair.finish(pair.guest, id, other)
        let loss = try await pair.guest.refresh(id)
        #expect(loss?.outcome == .loss && loss?.rival == local.record.local && loss?.finalizationPending == false)
        #expect(pair.b.writes == [.save, .end(.loss)])
        #expect(try pair.guest.store.load(id)?.detail.rivalTape == local.detail.localTape)
        pair.a.offline = false
        pair.alice.offline = false
        let win = try await pair.host.refresh(id)
        #expect(win?.outcome == .win && win?.rival == reply.record.local)
        #expect(try pair.host.store.load(id)?.detail.rivalTape == reply.detail.localTape)
        #expect(try pair.host.store.summary(second)?.phase == .ready)
        #expect(pair.alice.database.records.count == 1)
    }

    @Test func guestCanSubmitAndLeaveBeforeTheHostStarts() async throws {
        let pair = try ChallengePair()
        let id = try await pair.send()
        try await pair.accept(id)
        let other = try await pair.start(pair.guest, id)
        let reply = try pair.finish(pair.guest, id, other, forfeit: true)
        pair.b.loseReply = .passResult
        await #expect(throws: URLError.self) { try await pair.guest.refresh(id) }
        let waiting = try await pair.guest.refresh(id)
        #expect(waiting?.phase == .waiting && waiting?.local == reply.record.local)
        pair.b.offline = true
        pair.bob.offline = true
        let host = try await pair.host.refresh(id)
        #expect(host?.phase == .ready && host?.rival == nil && host?.canReview == false)
        let session = try await pair.start(pair.host, id)
        try pair.finish(pair.host, id, session)
        pair.a.loseReply = .end(.win)
        await #expect(throws: URLError.self) { try await pair.host.refresh(id) }
        let local = try #require(try pair.host.store.load(id))
        #expect(local.record.outcome == .win && local.record.finalizationPending == true)
        #expect(try pair.host.store.challengeWork() == [id])
        let confirmed = try await pair.host.refresh(id)
        #expect(confirmed?.finalizationPending == false && confirmed?.outcome == .win)
        #expect(try pair.host.store.challengeWork().isEmpty)
        pair.b.offline = false
        pair.bob.offline = false
        let resolved = try await pair.guest.refresh(id)
        #expect(resolved?.outcome == .loss)
        #expect(pair.a.writes == [.pass, .end(.win)] && pair.b.writes == [.passResult])
        #expect(pair.alice.database.records.isEmpty)
    }

    @Test func lostHostReceiptAndFailedGameCenterEndDoNotRequireAnotherSubmission() async throws {
        let pair = try ChallengePair()
        let id = try await pair.send()
        let session = try await pair.start(pair.host, id)
        let outbox = try pair.finish(pair.host, id, session)
        pair.alice.loseReply = true
        await #expect(throws: URLError.self) { try await pair.host.refresh(id) }
        #expect(try pair.host.store.load(id) == outbox)
        pair.a.offline = true
        pair.alice.offline = true

        try await pair.accept(id)
        let other = try await pair.start(pair.guest, id)
        try pair.finish(pair.guest, id, other)
        pair.b.failBeforeWrite = .end(.loss)
        await #expect(throws: URLError.self) { try await pair.guest.refresh(id) }
        let store = MatchStore(container: pair.guest.store.container, scope: opponent.id)
        let received = try #require(try store.load(id))
        #expect(received.record.outcome == .loss && received.record.finalizationPending == true)
        #expect(received.detail.rivalTape == outbox.detail.localTape && pair.b.writes == [.save])
        #expect(try store.challengeWork() == [id])
        let resumed = Turns(me: opponent, store: store, transport: pair.b, challenges: pair.bob)
        try await resumed.refresh(id)
        #expect(pair.b.writes == [.save, .end(.loss)] && pair.alice.database.records.count == 1)
        #expect(try store.challengeWork().isEmpty)
        pair.a.offline = false
        pair.alice.offline = false
        try await pair.host.refresh(id)
        let recovered = try #require(try pair.host.store.load(id))
        #expect(recovered.record.outcome == .win && recovered.detail.localTape == outbox.detail.localTape)
        #expect(pair.alice.database.saves == 4 && pair.alice.database.records.isEmpty)
        #expect(try await store.career().competition().record.losses == 1)
    }

    @Test func overlappingRoundsCanResolveBeforeOfficialCompletion() async throws {
        let pair = try ChallengePair()
        let id = try await pair.send()
        try await pair.accept(id)
        let first = try await pair.start(pair.guest, id)
        let second = try await pair.start(pair.host, id)
        #expect(first.round.deadline != second.round.deadline && first.round.homes == second.round.homes)
        try pair.finish(pair.guest, id, first)
        let waiting = try await pair.guest.refresh(id)
        #expect(waiting?.phase == .waiting && pair.b.writes == [.save])
        pair.b.offline = true
        pair.bob.offline = true
        let playing = try await pair.host.refresh(id)
        #expect(playing?.phase == .playing && playing?.rival == nil && second.round.end == nil)
        let outbox = try pair.finish(pair.host, id, second)
        let result = try await pair.host.refresh(id)
        #expect(result?.finalizationPending == true && result?.outcome == .win && pair.a.writes == [.pass])
        let saved = try #require(try pair.host.store.load(id))
        #expect(try saved.checkedArchive(playerID: challenger.id) == saved)
        let wrongCloud = CloudOwner(account: "bob", player: challenger.id)
        #expect(throws: ChallengeError.changedAccount) { try CloudItem.game(saved).checked(owner: wrongCloud) }
        #expect(try saved.merging(server: outbox) == saved)
        #expect(try pair.host.store.incorporate(saved) == nil)
        pair.b.offline = false
        pair.bob.offline = false
        try await pair.guest.refresh(id)
        #expect(pair.b.writes == [.save, .end(.loss)])
        pair.a.listed = false
        pair.alice.failCleanup = true
        let arena = Arena()
        arena.me = challenger
        arena.store = pair.host.store
        arena.turns = pair.host
        await arena.sync()
        #expect(try pair.host.store.summary(id)?.finalizationPending == false)
        #expect(try pair.host.store.challengeWork() == [id])
        pair.alice.failCleanup = false
        await arena.sync()
        let official = try #require(try pair.host.store.load(id))
        #expect(try official.merging(server: saved) == official)
        #expect(try pair.host.store.challengeWork().isEmpty && pair.alice.database.records.isEmpty)
        let data = try await pair.host.store.career()
        #expect(data.lifetime.games == 1 && data.competition().record.wins == 1)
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
        #expect(pair.a.writes == [.pass] && pair.b.writes == [.save, .end(nil)])
        for player in [pair.host, pair.guest] {
            let game = try #require(try player.store.load(id))
            #expect(game.record.phase == .completed && game.record.outcome == nil)
            #expect(game.record.hasForfeit && game.detail.localTape != nil && game.detail.rivalTape != nil)
            let data = try await player.store.career()
            #expect(data.lifetime.games == 1 && data.competition().record.games == 0)
        }
    }

    @Test(arguments: [ChallengeSeat.host, .guest])
    func onlyOnePhoneCanStartEachSeat(_ seat: ChallengeSeat) async throws {
        let pair = try ChallengePair()
        let id = try await pair.send()
        try await pair.accept(id)
        let phone = seat == .host ? pair.host : pair.guest
        let other = Turns(me: phone.me, store: MatchStore(container: phone.store.container, scope: "phone-2"),
                          transport: FriendPort(pair.a.service, host: seat == .host), challenges: phone.challenges)
        async let first = try? phone.claim(id)
        async let second = try? other.claim(id)
        let (one, two) = await (first, second)
        #expect((one != nil) != (two != nil))
        let loser = one == nil ? phone : other
        let reserved = try await loser.refresh(id)
        #expect(reserved?.phase == .claimedElsewhere && reserved?.canDecline == false)
        await #expect(throws: MatchError.self) { try await loser.claim(id) }
        await #expect(throws: MatchError.self) { try await loser.respond(id, accept: false) }
        #expect(pair.b.writes.isEmpty && pair.a.writes == [.pass])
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
            pair.b.loseReply = .decline
            await #expect(throws: URLError.self) { try await pair.guest.respond(id, accept: false) }
            try await pair.guest.refresh(id)
        } else {
            try await pair.guest.refresh(id)
            pair.bob.owner = nil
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
        #expect(pair.b.writes == [.decline] && pair.alice.database.records.isEmpty)
        await #expect(throws: MatchError.self) { try await pair.host.claim(id) }
    }

    @Test func restartAfterAmbiguousInvitationClaimAndInterruptedPlay() async throws {
        let pair = try ChallengePair()
        pair.a.loseReply = .pass
        await #expect(throws: URLError.self) { try await pair.send() }
        let sending = try #require(try pair.host.store.records(active: true).first)
        #expect(sending.phase == .sending)
        let id = sending.id
        try await pair.host.refresh(id)
        pair.alice.loseReply = true
        await #expect(throws: URLError.self) { try await pair.host.claim(id) }
        let sibling = Turns(me: challenger, store: MatchStore(container: pair.host.store.container, scope: "phone-2"),
                            transport: FriendPort(pair.a.service, host: true), challenges: pair.alice)
        let reserved = try await sibling.refresh(id)
        #expect(reserved?.phase == .claimedElsewhere && reserved?.opponent == nil)
        await #expect(throws: MatchError.self) { try await sibling.claim(id) }
        _ = try await pair.start(pair.host, id)
        let store = MatchStore(container: pair.host.store.container, scope: challenger.id)
        try store.recoverUnfinished()
        let restarted = Turns(me: challenger, store: store, transport: pair.a, challenges: pair.alice)
        pair.alice.offline = true
        await #expect(throws: URLError.self) { try await restarted.refresh(id) }
        pair.alice.offline = false
        pair.alice.loseReply = true
        await #expect(throws: URLError.self) { try await restarted.refresh(id) }
        #expect(try store.summary(id)?.phase == .submitting)
        let sent = try await restarted.refresh(id)
        let other = try await sibling.refresh(id)
        #expect(sent?.phase == .waiting && sent?.local?.forfeited == true && other?.local == sent?.local)
        #expect(pair.a.writes == [.pass] && pair.alice.database.saves == 3)
    }

    @Test func wrongAccountsAndEnvironmentsCannotStartOrReadResults() async throws {
        let pair = try ChallengePair()
        pair.alice.owner = nil
        await #expect(throws: ChallengeError.account) { try await pair.send() }
        #expect(pair.a.service.matches.isEmpty)
        pair.alice.owner = "alice"
        let id = try await pair.send()
        let other = Turns(me: opponent, store: MatchStore(container: pair.host.store.container, scope: "another"),
                          transport: pair.b, challenges: TestChallengeCloud(.init(), owner: "bob"))
        await #expect(throws: ChallengeError.missing) { try await other.respond(id, accept: true) }
        #expect(pair.a.service.matches[id]?.invited == true)
        try await pair.accept(id)
        await #expect(throws: ChallengeError.missing) { try await other.claim(id) }
        let session = try await pair.start(pair.guest, id)
        try pair.finish(pair.guest, id, session)
        try await pair.guest.refresh(id)
        pair.alice.owner = "bob"
        await #expect(throws: ChallengeError.changedAccount) { try await pair.host.claim(id) }
        pair.bob.owner = "alice"
        let switched = Turns(me: opponent, store: other.store, transport: pair.b, challenges: pair.bob)
        await #expect(throws: ChallengeError.changedAccount) { try await switched.refresh(id) }
        #expect(try other.store.summary(id)?.local == nil)
        let stranger = Turns(me: Player(id: "x", name: challenger.name), store: other.store,
                             transport: pair.a, challenges: pair.alice)
        await #expect(throws: MatchError.invalid) { try await stranger.refresh(id) }
        #expect(try other.store.recent().isEmpty)
    }

    @Test func staleGameCenterDataCannotReopenAnInviteOrResendADeliveredRound() async throws {
        let pair = try ChallengePair()
        let id = try await pair.send()
        let invite = try #require(pair.a.service.matches[id])
        try await pair.accept(id)
        let before = try #require(pair.a.service.matches[id])
        pair.a.service.matches[id] = invite
        let accepted = try await pair.guest.refresh(id)
        #expect(accepted?.phase == .ready)
        pair.a.service.matches[id] = before
        let session = try await pair.start(pair.guest, id)
        try pair.finish(pair.guest, id, session)
        let sent = try await pair.guest.refresh(id)
        #expect(sent?.phase == .waiting)
        pair.a.service.matches[id] = before
        let reread = try await pair.guest.refresh(id)
        #expect(reread == sent && pair.b.writes == [.passResult])
    }

    @Test func cannotStripTheTicketOrDowngradeAnOpenChallenge() async throws {
        let pair = try ChallengePair()
        let id = try await pair.send()
        let data = try #require(pair.a.service.matches[id]?.data)
        var wire = try MatchWire.decode(TurnState.self, from: data)
        wire.seatFormat = 1
        pair.a.service.matches[id]?.data = try wire.packed(limit: 65_536)
        await #expect(throws: MatchError.incompatible) { try await pair.host.refresh(id) }
        wire.challenge = nil
        pair.a.service.matches[id]?.data = try wire.packed(limit: 65_536)
        await #expect(throws: MatchError.invalid) { try await pair.host.claim(id) }
        #expect(pair.alice.database.saves == 1 && pair.a.writes == [.pass])
    }

    @Test func nativeDeclineCanBeRecoveredWithoutICloudDuringHostPlay() async throws {
        let pair = try ChallengePair()
        let id = try await pair.send()
        let session = try await pair.start(pair.host, id)
        try await pair.guest.refresh(id)
        pair.bob.owner = nil
        pair.b.loseReply = .decline
        await #expect(throws: URLError.self) { try await pair.guest.respond(id, accept: false) }
        let closed = try await pair.guest.refresh(id)
        #expect(closed?.phase == .declined && closed?.local == nil)
        #expect(try pair.guest.store.challengeWork().isEmpty)
        let playing = try await pair.host.refresh(id)
        #expect(playing?.phase == .playing)
        let personal = try pair.finish(pair.host, id, session)
        try await pair.host.refresh(id)
        let saved = try #require(try pair.host.store.load(id))
        #expect(saved.record.phase == .declined && saved.detail == personal.detail)
    }

    @Test(arguments: [false, true])
    func challengeScreens(large: Bool) async throws {
        let pair = try ChallengePair()
        let config = GameConfig(size: large ? 7 : 6)
        func arena(for turns: Turns) -> Arena {
            let arena = Arena()
            arena.store = turns.store
            arena.me = turns.me
            arena.center.updateAccount(turns.me, restricted: false)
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
                            transport: pair.b, challenges: pair.bob)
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
        #expect(host.matchNotes[id] == nil && pending.record.finalizationPending == true)
        try await show(ResultsView(match: pending, board: board), in: host, "finalizing")
        await guest.sync(id)
        await host.sync(id)
        let complete = try #require(try pair.host.store.load(id))
        #expect(complete.record.outcome == .win && complete.record.finalizationPending == false)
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
