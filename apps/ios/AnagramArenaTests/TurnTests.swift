import Foundation
import SwiftUI
import Testing
@testable import AnagramArena

@MainActor
struct TurnTests {
    @Test func notificationOpensOnlyTheIntendedOwnersPreview() async throws {
        let arena = Arena()
        arena.screen = .menu
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: challenger.id)
        arena.store = store
        arena.me = challenger
        let port = FriendPort()
        let turns = Turns(me: challenger, store: store, transport: port)
        arena.turns = turns
        let (board, rank) = try await BoardLibrary.shared.prepare(.standard)
        let initial = try await turns.create(friend: nil, config: .standard, board: board, rank: rank)
        arena.pendingRoute = (challenger.id, initial.id)
        await arena.sync(initial.id)
        guard case .menu = arena.screen else { Issue.record("Routed in background"); return }
        arena.foreground = true
        arena.pendingRoute = (opponent.id, initial.id)
        arena.routeIfPossible()
        guard case .menu = arena.screen else { Issue.record("Routed the wrong account"); return }
        arena.pendingRoute = (challenger.id, initial.id)
        arena.routeNeedsRefresh = true
        port.offline = true
        await arena.sync(initial.id)
        arena.routeIfPossible()
        guard case .menu = arena.screen else { Issue.record("Routed a stale local preview"); return }
        port.offline = false
        await arena.sync(initial.id)
        guard case .turn(let id) = arena.screen else { Issue.record("Expected a turn preview"); return }
        #expect(id == initial.id && arena.pendingRoute == nil && arena.current == nil)
        #expect(try store.summary(id)?.started == nil && port.submissions == 0)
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

    @Test(arguments: BoardPool.allCases)
    func publicCommitmentAndUnlistedPendingSubmission(pool: BoardPool) async throws {
        let arena = Arena()
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: challenger.id)
        let port = FriendPort()
        let turns = Turns(me: challenger, store: store, transport: port)
        arena.me = challenger
        arena.store = store
        arena.turns = turns
        let config = GameConfig(pool: pool)
        let (board, rank) = try await BoardLibrary.shared.prepare(config)
        if pool != .top1000 {
            await #expect(throws: MatchError.self) {
                try await turns.create(friend: nil, config: config, board: board, rank: rank)
            }
            return
        }
        let game = try await turns.create(friend: nil, config: config, board: board, rank: rank)
        #expect(!game.canDecline && game.phase == .ready)
        await #expect(throws: MatchError.self) { try await turns.respond(game.id, accept: false) }
        var (match, _) = try await turns.claim(game.id)
        let date = Date.now
        try match.record.begin(at: date)
        try match.record.finish(Performance(start: date, elapsedMS: 60_000))
        try store.save(match)
        arena.reloadRows()
        try await render(HomeView().environment(arena), name: "Public pending")
        port.listed = false
        await arena.sync()
        #expect(try store.summary(game.id)?.phase == .waiting && port.submissions == 1)
    }

    @Test func discardBadReplayButNotResults() async throws {
        let (board, rank) = try await BoardLibrary.shared.prepare(.standard)
        let plan = MatchPlan(mode: .quick, config: .standard, board: board, rank: rank)
        let score = Performance(start: .now, elapsedMS: 60_000)
        var state = MatchState(plan: plan, hostID: challenger.id, opponent: opponent, attempt: UUID(),
                               local: SharedRound(result: score, tape: Data([1, 255])))
        let (filtered, _) = try await state.validated(id: plan.id, me: challenger)
        #expect(filtered.local == SharedRound(result: score))
        let result = try JSONSerialization.jsonObject(with: JSONEncoder().encode(score))
        let damaged = try JSONSerialization.data(withJSONObject: ["result": result, "tape": "not base64!"])
        #expect(try JSONDecoder().decode(SharedRound.self, from: damaged) == SharedRound(result: score))
        var tampered = score
        tampered.words.append(WordHit(word: "?", points: Int.max, ms: 10))
        state.local = SharedRound(result: tampered)
        await #expect(throws: MatchError.self) { try await state.validated(id: plan.id, me: challenger) }
    }

    @Test func completedTurnSurvivesAReplayFormatChange() async throws {
        let (board, rank) = try await BoardLibrary.shared.prepare(.standard)
        var plan = MatchPlan(mode: .quick, config: .standard, board: board, rank: rank)
        plan.versions.replay += 1
        var state = MatchState(plan: plan, hostID: challenger.id, opponent: opponent)
        await #expect(throws: MatchError.self) { try await state.validated(id: plan.id, me: challenger) }
        let result = Performance(start: .now, elapsedMS: 60_000)
        let other = Performance(start: .now, elapsedMS: 10_000, forfeited: true)
        state.attempt = UUID()
        state.local = SharedRound(result: result, tape: Data([2]))
        state.rival = SharedRound(result: other, tape: Data([2]))
        state.completed = 1_800_000_000_000
        let (validated, _) = try await state.validated(id: plan.id, me: challenger)
        let saved = try validated.merge(nil, me: challenger, board: board)
        #expect(saved.record.local == result && saved.record.rival == other && saved.record.outcome == .win)
        #expect(saved.detail.localTape == nil && saved.detail.rivalTape == nil)
        #expect(saved.detail.solutions == board.solutions)
    }
}
