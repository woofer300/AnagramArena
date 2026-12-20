import Foundation
import GameKit
import SwiftUI
import Testing
import UIKit
@testable import AnagramArena

@MainActor
private final class TestChannel: LiveChannel {
    var packets: [Data] = []
    var closed = false

    func sendData(toAllPlayers data: Data, with mode: GKMatch.SendDataMode) throws {
        if closed { throw URLError(.networkConnectionLost) }
        let packet = try LivePacket.decode(data)
        if case .progress = packet.message { #expect(mode == .unreliable) }
        else { #expect(mode == .reliable) }
        packets.append(data)
    }

    func disconnect() { closed = true }
}

@MainActor
private final class LivePair {
    private final class Time { var value = ContinuousClock.now }
    private let time: Time
    let host: LiveRoom
    let guest: LiveRoom
    let a = TestChannel()
    let b = TestChannel()
    let board: Board
    let plan: MatchPlan
    var starts: [ContinuousClock.Instant] = []
    var hostGame: SavedMatch?
    var guestGame: SavedMatch?
    var hostSaves: [SavedMatch] = []
    var guestSaves: [SavedMatch] = []

    init(config: GameConfig = .standard, friend: Player = opponent) async throws {
        let (board, percentile) = try await BoardLibrary.shared.prepare(config)
        let plan = MatchPlan(mode: .live, config: config, board: board, percentile: percentile)
        self.board = board
        self.plan = plan
        let time = Time()
        self.time = time
        host = LiveRoom(me: challenger, friend: friend, plan: plan, board: board, clock: { time.value })
        time.value += .seconds(2)
        guest = LiveRoom(me: friend, friend: challenger, clock: { time.value + .seconds(500) })
        host.start = { [weak self] game, _, at in
            self?.hostGame = game
            self?.starts.append(at)
            return true
        }
        guest.start = { [weak self] game, _, at in
            self?.guestGame = game
            self?.starts.append(at - .seconds(500))
            return true
        }
        host.persist = { [weak self] in self?.hostSaves.append($0) }
        guest.persist = { [weak self] in self?.guestSaves.append($0) }
        host.connected(a)
        guest.connected(b)
        try await deliver()
        try #require(host.phase == .ready && guest.phase == .ready && guest.plan == plan)
    }

    func deliver(dropReceipt: Bool = false) async throws {
        for _ in 0..<40 {
            guard !a.packets.isEmpty || !b.packets.isEmpty else { return }
            if !a.packets.isEmpty {
                await guest.receive(a.packets.removeFirst(), from: challenger.id, via: b)
            }
            if !b.packets.isEmpty {
                let data = b.packets.removeFirst()
                if dropReceipt, case .receipt = try LivePacket.decode(data).message { continue }
                await host.receive(data, from: guest.me.id, via: a)
            }
        }
        Issue.record("The live protocol did not become idle.")
    }

    func advance(_ seconds: Double, tick: Bool = true) {
        time.value += .seconds(seconds)
        guard tick else { return }
        host.tick()
        guest.tick()
    }

    func start() async throws {
        guest.confirmReady()
        try await deliver()
        #expect(host.remoteReady && host.phase == .ready && starts.isEmpty)
        host.confirmReady()
        try await deliver()
        try #require(host.phase == .countdown && guest.phase == .countdown)
        for count in (1...3).reversed() {
            advance(1)
            #expect(host.remaining == count && guest.remaining == count && starts.isEmpty)
        }
        advance(1)
        try #require(host.phase == .playing && guest.phase == .playing)
        #expect(starts == [time.value, time.value])
    }

    func completed(_ original: SavedMatch, forfeit: Bool = false) throws -> SavedMatch {
        var game = original
        let date = Date.now
        let origin = ContinuousClock.now
        try game.record.begin(at: date)
        let session = PlaySession(board: board, seconds: 60, at: origin, homes: plan.homes, date: date)
        if forfeit {
            session.send(.forfeit, at: origin + .seconds(8))
        } else {
            let word = try #require(board.solutions.first { $0.count == plan.config.size })
            for letter in word {
                let column = try #require(plan.homes.indices.first {
                    guard let id = session.round.tile(at: .bank($0)) else { return false }
                    return board.letters[id] == letter
                })
                session.send(.tap(.bank(column)), at: origin + .seconds(1))
            }
            session.send(.submit, at: origin + .seconds(2))
            session.send(.shuffle, at: origin + .seconds(60))
        }
        try game.record.finish(session.recording.result)
        game.detail.localTape = session.recording.data
        return game
    }
}

@MainActor
func render<V: View>(_ view: V, name: String, width: CGFloat = 375, height: CGFloat = 647) async throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.overrideUserInterfaceStyle = .dark
    window.tintColor = UIColor(named: "AccentColor")
    let root = UIViewController()
    window.rootViewController = root
    window.isHidden = false
    defer { window.isHidden = true }
    let controller = UIHostingController(rootView: view.foregroundStyle(Ink.ivory)
        .tint(Ink.lime).background { ArenaBackdrop() }.preferredColorScheme(.dark))
    controller.safeAreaRegions = []
    root.addChild(controller)
    root.view.addSubview(controller.view)
    controller.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
    controller.didMove(toParent: root)
    controller.view.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(340))
    let image = UIGraphicsImageRenderer(size: controller.view.bounds.size).image { _ in
        controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
    }
    #expect(image.size == CGSize(width: width, height: height))
    Attachment.record(try #require(image.pngData()), named: "\(name).png")
}

struct LiveTests {
    @Test @MainActor func fullExchangeWithReconnectEarlyForfeitAndLostReceipt() async throws {
        let pair = try await LivePair()
        try await pair.start()
        let host = try #require(pair.hostGame)
        let guest = try #require(pair.guestGame)
        #expect(host.record.plan == guest.record.plan && host.detail == guest.detail)
        pair.advance(2)
        pair.host.update(score: 3_000, count: 1)
        try await pair.deliver()
        #expect(pair.guest.progress.score == 3_000)
        let bad = LiveProgress(sequence: 3, score: 3_100, count: 2)
        let stale = try LivePacket(id: "unrelated", message: .progress(bad)).encoded()
        let spoofed = try LivePacket(id: pair.plan.id, message: .progress(bad)).encoded()
        await pair.guest.receive(stale, from: challenger.id, via: pair.b)
        await pair.guest.receive(spoofed, from: "stranger", via: pair.b)
        await pair.guest.receive(spoofed, from: challenger.id, via: pair.a)
        #expect(pair.guest.progress.score == 3_000)
        pair.host.disconnected()
        pair.advance(6)
        #expect(pair.host.reconnecting)
        pair.host.connected(pair.a)
        #expect(!pair.host.reconnecting && pair.starts.count == 2)
        pair.guest.finish(try pair.completed(guest, forfeit: true))
        try await pair.deliver()
        #expect(pair.hostSaves.isEmpty && pair.guestSaves.isEmpty && pair.host.phase == .playing)
        pair.advance(52)
        let completed = try pair.completed(host)
        pair.host.finish(completed)
        try await pair.deliver(dropReceipt: true)
        #expect(pair.guest.phase == .closed && pair.guestSaves.last?.record.outcome == .loss)
        #expect(pair.host.phase == .exchanging && pair.hostSaves.last?.record.deliveryUnconfirmed == true)
        #expect(pair.guestSaves.last?.detail.rivalTape == completed.detail.localTape)
        pair.advance(1.1)
        try await pair.deliver()
        let result = try #require(pair.hostSaves.last)
        #expect(pair.host.phase == .closed && result.record.deliveryUnconfirmed == false)
        #expect(result.record.outcome == .win && result.record.rival?.forfeited == true)
        #expect(CareerData(pair.hostSaves.map(\.record)).competition().record.games == 1)
    }

    @Test @MainActor func lostLiveLinkDoesNotExtendPlayOrInventAWin() async throws {
        let pair = try await LivePair()
        try await pair.start()
        pair.host.disconnected()
        pair.advance(8)
        pair.host.connected(pair.a)
        #expect(pair.a.closed && pair.host.phase == .playing && pair.starts.count == 2)
        pair.advance(52)
        let game = try pair.completed(#require(pair.hostGame))
        pair.host.finish(game)
        let result = try #require(pair.hostSaves.last)
        #expect(result.record.phase == .interrupted && result.record.outcome == nil)
        #expect(result.record.local == game.record.local && result.detail == game.detail)
    }

    @Test(arguments: [false, true])
    @MainActor func queuedFinalCannotOutrunExpiry(disconnected: Bool) async throws {
        let pair = try await LivePair()
        try await pair.start()
        let own = try pair.completed(#require(pair.hostGame))
        pair.advance(60, tick: false)
        pair.host.finish(own)
        pair.guest.finish(try pair.completed(#require(pair.guestGame)))
        if disconnected { pair.host.disconnected() }

        // On resuming, GameKit can deliver queued callbacks before the timer wakes.
        pair.advance(disconnected ? 8 : 12.1, tick: false)
        try await pair.deliver()
        pair.host.tick()
        let saved = try #require(pair.hostSaves.last)
        #expect(pair.host.phase == .closed && saved.record.phase == .interrupted)
        #expect(saved.record.local == own.record.local && saved.detail == own.detail)
        #expect(saved.record.rival == nil && saved.record.outcome == nil)
    }

    @Test @MainActor func lateReceiptDoesNotConfirmDeliveryOrEraseResults() async throws {
        let pair = try await LivePair()
        try await pair.start()
        pair.advance(60, tick: false)
        pair.host.finish(try pair.completed(#require(pair.hostGame)))
        pair.guest.finish(try pair.completed(#require(pair.guestGame)))
        try await pair.deliver(dropReceipt: true)
        let verified = try #require(pair.hostSaves.last)
        #expect(verified.record.rival != nil && verified.record.deliveryUnconfirmed == true)

        pair.advance(12.1, tick: false)
        let late = try LivePacket(id: pair.plan.id, message: .receipt).encoded()
        await pair.host.receive(late, from: opponent.id, via: pair.a)
        pair.host.tick()
        #expect(pair.host.phase == .closed && pair.hostSaves.last == verified)
    }

    @Test func deadlineUsesLowestLatencyAndRejectsDuplicateSamples() throws {
        var samples = ClockSamples()
        for i in 0..<5 {
            let sent = Double(i)
            let echo = sent + 120 + (i == 3 ? 0.02 : 0.1)
            samples.probe(at: sent)
            let stale = samples.receive(echo: sent - 1, peer: echo, now: sent + 0.1)
            let accepted = samples.receive(echo: sent, peer: echo, now: sent + (i == 3 ? 0.04 : 0.5))
            let duplicate = samples.receive(echo: sent, peer: echo, now: sent + 0.2)
            #expect(!stale && accepted && !duplicate)
        }
        let start = try #require(samples.start(now: 5))
        #expect(abs(start.peer - start.local - 120) < 0.0001)
        #expect(start.local > 8)
    }

    @Test func progressAndPacketLimits() throws {
        let plan = testMatch(.live).record.plan
        let valid = LiveProgress(sequence: 2, score: 200, count: 2)
        #expect(valid.follows(.zero, plan: plan))
        #expect(!valid.follows(valid, plan: plan))
        #expect(!LiveProgress(sequence: 1, score: 300, count: 3).follows(valid, plan: plan))
        #expect(!LiveProgress(sequence: 3, score: Int.max, count: 3).follows(valid, plan: plan))
        #expect(!LiveProgress(sequence: 3, score: 300, count: Int.max).follows(valid, plan: plan))
        #expect(!LiveProgress(sequence: 3, score: 400, count: 3).follows(valid, plan: plan))
        #expect(!LiveProgress(sequence: 5, score: 501, count: 5).follows(valid, plan: plan))
        let update = try LivePacket(id: plan.id, message: .progress(valid)).encoded()
        #expect(update.count < 1_000)
        #expect(throws: MatchError.self) { try LivePacket.decode(Data(repeating: 0, count: 64_001)) }
        let start = Date.now
        let round = SharedRound(result: Performance(start: start, elapsedMS: 60_000),
                                tape: Data(repeating: 1, count: MatchWire.capacity))
        let final = try LivePacket.final(id: plan.id, round: round)
        guard case .result(let bytes) = try LivePacket.decode(final).message else {
            Issue.record("Missing final")
            return
        }
        let recovered = try MatchWire.decode(SharedRound.self, from: bytes)
        #expect(recovered.tape == nil && recovered.result == round.result)
    }

    @Test @MainActor func interruptedDeliveryNeverInventsAnOpponent() throws {
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: "live")
        var match = testMatch(.live)
        try match.record.begin()
        try match.record.finish(Performance(start: .now, elapsedMS: 60_000))
        try store.save(match)
        try store.recoverUnfinished()
        let restored = try #require(try store.summary(match.record.id))
        #expect(restored.phase == .interrupted && restored.outcome == nil && restored.rival == nil)
        #expect(restored.local == match.record.local)
    }

    @Test @MainActor func compactLivePlay() async throws {
        let config = GameConfig(size: 7)
        let friend = Player(id: "friend", name: "The Longest Nickname In The Arena")
        let pair = try await LivePair(config: config, friend: friend)
        let arena = Arena()
        let setup = Setup(mode: .live, opponent: friend, config: config)
        try await render(SetupView(setup: setup).environment(arena), name: "Live setup")
        try await render(LiveLobby(room: pair.host).environment(arena), name: "Live lobby")
        try await pair.start()
        pair.guest.update(score: pair.plan.maximum, count: pair.plan.total)
        try await pair.deliver()
        #expect(pair.host.progress.score == pair.plan.maximum && pair.host.progress.count == pair.plan.total)
        let session = PlaySession(board: pair.board, seconds: config.seconds, homes: pair.plan.homes)
        try await render(PlayView(session: session, mode: .live, live: pair.host), name: "Compact live HUD")
    }

    @Test @MainActor func countdownCanBeCancelledBeforeEitherBoardAppears() async throws {
        let pair = try await LivePair()
        pair.host.confirmReady()
        try await pair.deliver()
        #expect(pair.guest.remoteReady && !pair.guest.ready && pair.guest.phase == .ready)
        try await render(LiveLobby(room: pair.guest).environment(Arena()), name: "Ready lobby")
        pair.guest.confirmReady()
        try await pair.deliver()
        pair.advance(1)
        #expect(pair.host.remaining == 3 && pair.guest.remaining == 3)
        try await render(LiveLobby(room: pair.host).environment(Arena()), name: "Live countdown")
        pair.guest.cancel()
        try await pair.deliver()
        pair.advance(5)
        #expect(pair.host.phase == .closed && pair.guest.phase == .closed && pair.starts.isEmpty)
        #expect(pair.hostSaves.isEmpty && pair.guestSaves.isEmpty)
    }
}
