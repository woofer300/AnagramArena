import Foundation
import Observation

@MainActor
protocol LiveChannel: AnyObject {
    func send(_ data: Data) throws
    func disconnect()
}

@Observable
final class LiveRoom {
    enum Phase { case connecting, checking, ready, syncing, countdown, playing, exchanging, closed }

    let me: Player
    let friend: Player
    let host: Bool
    private(set) var phase = Phase.connecting
    private(set) var plan: MatchPlan?
    private(set) var ready = false
    private(set) var remoteReady = false
    private(set) var remaining = 0
    private(set) var progress = LiveProgress.zero
    private(set) var reconnecting = false
    private(set) var issue: String?
    private let clock: () -> ContinuousClock.Instant
    private let origin: ContinuousClock.Instant
    private var now: Double { (clock() - origin) / .seconds(1) }
    private var board: Board?
    private var link: (any LiveChannel)?
    private var samples = ClockSamples()
    private var scheduled: Double?
    private var loading = false
    private var sequence = 0
    private var sent = LiveProgress.zero
    private var own: SavedMatch?
    private var remote: SharedRound?
    private var finalData: Data?
    private var acknowledged = false
    private var disconnectedAt: Double?
    private var tickTask: Task<Void, Never>?
    private var lastProgress = 0.0
    private var lastRetry = 0.0
    private var syncingAt = 0.0
    private var started = false
    private var expired = false
    var start: ((SavedMatch, Board, ContinuousClock.Instant) -> Bool)?
    var persist: ((SavedMatch) -> Void)?
    var abandonLobby: (() -> Void)?
    var warning: (() -> Void)?

    init(me: Player, friend: Player, plan: MatchPlan? = nil, board: Board? = nil,
         clock: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.me = me
        self.friend = friend
        self.plan = plan
        self.board = board
        self.clock = clock
        origin = clock()
        host = plan != nil
    }

    func connect(_ socket: LiveSocket) {
        guard phase == .connecting else { return }
        link = socket
        socket.open(self)
        tickTask = Task { [weak self] in
            while !Task.isCancelled, let next = self?.nextTick {
                do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
                self?.tick()
            }
        }
    }

    func connected(_ channel: any LiveChannel) {
        guard phase != .closed, link == nil || channel === link, checkDeliveryWindow() else { return }
        link = channel
        reconnecting = false
        disconnectedAt = nil
        if phase == .connecting {
            phase = .checking
            if host, let plan { send(.plan(plan)) }
        } else if started {
            if sent.sequence > 0 { send(.progress(sent)) }
            if let finalData { sendFinal(finalData) }
        }
    }

    func confirmReady() {
        guard phase == .ready, !ready else { return }
        ready = true
        send(.ready)
        synchronize()
    }

    private func synchronize() {
        guard ready, remoteReady, phase == .ready else { return }
        phase = .syncing
        syncingAt = now
        if host { probe() }
    }

    private func probe() {
        let stamp = now
        samples.probe(at: stamp)
        send(.probe(stamp))
    }

    private func send(_ message: LivePacket.Message) {
        guard let link, let plan, phase != .closed else { return }
        do {
            let packet = LivePacket(id: plan.id, message: message)
            try link.send(packet.encoded())
        } catch {
            if started { disconnected() }
            else { fail(error.localizedDescription) }
        }
    }

    func receive(_ data: Data, from player: String, via channel: any LiveChannel) async {
        guard channel === link, player == friend.id, checkDeliveryWindow() else { return }
        do { try await receive(LivePacket.decode(data)) }
        catch { fail(error.localizedDescription) }
    }

    private func receive(_ packet: LivePacket) async throws {
        if phase == .closed, remote != nil, packet.id == plan?.id, case .result = packet.message {
            let receipt = try LivePacket(id: packet.id, message: .receipt).encoded()
            try link?.send(receipt)
            return
        }
        guard phase != .closed else { return }
        if case .plan(let incoming) = packet.message {
            guard !host, phase == .checking || phase == .ready, !loading,
                  incoming.mode == .live, packet.id == incoming.id else { return }
            if plan == nil {
                loading = true
                defer { loading = false }
                let checked = try await BoardLibrary.shared.validate(incoming)
                guard phase == .checking else { return }
                board = checked
                plan = incoming
                phase = .ready
            }
            guard plan == incoming else { throw MatchError.invalid }
            send(.loaded)
            return
        }
        guard let plan, let board, packet.id == plan.id else { return }
        switch packet.message {
        case .loaded where host && phase == .checking:
            phase = .ready
        case .ready where phase == .ready || (host && phase == .checking):
            remoteReady = true
            synchronize()
        case .probe(let echo) where !host && phase == .syncing:
            send(.echo(echo, now))
        case .echo(let echo, let stamp) where host && phase == .syncing && scheduled == nil:
            guard samples.receive(echo: echo, peer: stamp, now: now) else { return }
            if let target = samples.start(now: now) {
                scheduled = target.local
                send(.prepare(target.peer))
            } else { probe() }
        case .prepare(let stamp) where !host && phase == .syncing && scheduled == nil:
            guard (3...7).contains(stamp - now) else { throw MatchError.invalid }
            scheduled = stamp
            send(.scheduled)
        case .scheduled where host && phase == .syncing:
            guard let scheduled, scheduled - now >= 3 else { throw MatchError.invalid }
            send(.go)
            if phase == .syncing { phase = .countdown }
        case .go where !host && phase == .syncing:
            guard let scheduled, scheduled - now >= 2.9 else { throw MatchError.invalid }
            phase = .countdown
        case .progress(let update) where started && remote == nil:
            if update.follows(progress, plan: plan) { progress = update }
        case .result(let data) where started || phase == .countdown:
            // The peer may have forfeited. Never publish its words until our
            // own round has ended; keep playing on the original deadline.
            if remote == nil {
                guard !loading, let scheduled else { return }
                loading = true
                defer { loading = false }
                let received = try await LivePacket.checkedResult(data, plan: plan, board: board)
                guard phase != .closed, checkDeliveryWindow() else { return }
                guard received.result.elapsed <= now - scheduled + 1 else { throw MatchError.invalid }
                remote = received
            }
            send(.receipt)
            resolveIfPossible()
        case .receipt where finalData != nil:
            acknowledged = true
            resolveIfPossible()
        case .cancel where !started:
            fail("Your friend left before the start.")
        default: break
        }
    }

    private var nextTick: ContinuousClock.Instant {
        // Wake on the negotiated boundaries, not on a polling interval.
        if phase == .countdown, let scheduled {
            let next = remaining == 0 ? 3 : remaining - 1
            return origin + .seconds(scheduled) - .seconds(next)
        }
        return clock() + .milliseconds(100)
    }

    private func begin(at instant: ContinuousClock.Instant) {
        guard phase == .countdown, let plan, let board else { return }
        let game = SavedMatch(record: MatchRecord(plan: plan, me: me, opponent: friend),
                              detail: MatchDetail(solutions: board.solutions))
        guard start?(game, board, instant) == true else {
            cancel()
            return
        }
        started = true
        phase = .playing
    }

    func update(score: Int, count: Int) {
        guard phase == .playing, checkDeliveryWindow() else { return }
        sequence += 1
        sent = LiveProgress(sequence: sequence, score: score, count: count)
        send(.progress(sent))
        lastProgress = now
    }

    func finish(_ game: SavedMatch) {
        guard phase == .playing, game.record.plan == plan, game.record.me.id == me.id,
              game.record.opponent?.id == friend.id, let local = game.record.local, own == nil else { return }
        let canSend = checkDeliveryWindow()
        phase = .exchanging
        own = game
        if canSend {
            do {
                let round = SharedRound(result: local, tape: game.detail.localTape)
                let data = try LivePacket.final(id: game.record.id, round: round)
                finalData = data
                sendFinal(data)
            } catch { expired = true }
        }
        resolveIfPossible()
    }

    private func sendFinal(_ data: Data) {
        lastRetry = now
        do { try link?.send(data) }
        catch { disconnected() }
    }

    // A socket callback can run before the first timer tick after suspension.
    // Expire transport only; the local round still runs to its own deadline.
    private func checkDeliveryWindow() -> Bool {
        guard !expired else { return false }
        guard started, let scheduled, let plan else { return true }
        let reconnectBy = disconnectedAt.map { $0 + 8 } ?? .infinity
        let exchangeBy = scheduled + Double(plan.config.seconds) + 12
        guard now >= min(reconnectBy, exchangeBy) else { return true }
        expired = true
        reconnecting = false
        disconnectedAt = nil
        link?.disconnect()
        link = nil
        resolveIfPossible()
        return false
    }

    private func resolveIfPossible() {
        guard var game = own, let local = game.record.local, phase == .exchanging else { return }
        if let remote {
            do {
                try game.record.resolve(other: remote.result, at: max(local.finish, remote.result.finish))
                game.detail.rivalTape = remote.tape
                game.record.deliveryUnconfirmed = !acknowledged
            } catch { game.record.phase = .interrupted }
        } else {
            guard expired else { return }
            game.record.phase = .interrupted
        }
        // Store the verified pair even if the receipt is still in flight.
        if game != own {
            own = game
            persist?(game)
        }
        guard expired || acknowledged else { return }
        // Leave the channel alive briefly for a duplicate final and its ACK.
        phase = .closed
        tickTask?.cancel()
        let channel = link
        Task {
            try? await Task.sleep(for: .seconds(2))
            channel?.disconnect()
        }
    }

    func tick() {
        switch phase {
        case .connecting, .checking:
            if now > 90 { fail("Your friend didn\u{2019}t connect. Try a new invitation.") }
            if host, phase == .checking, let plan, now - lastRetry > 1 {
                lastRetry = now
                send(.plan(plan))
            }
        case .syncing:
            if now - syncingAt > 12 { fail("The connection is too slow for a synchronized start.") }
        case .countdown:
            guard let scheduled else { return }
            let instant = origin + .seconds(scheduled)
            let left = (instant - clock()) / .seconds(1)
            if left <= 0 {
                begin(at: instant)
            } else if left <= 3, remaining != Int(ceil(left)) {
                remaining = Int(ceil(left))
                warning?()
            }
        case .playing, .exchanging:
            guard checkDeliveryWindow() else { return }
            if phase == .playing, sent.sequence > 0, now - lastProgress > 1 {
                lastProgress = now
                send(.progress(sent))
            }
            if phase == .exchanging, !acknowledged, let finalData, now - lastRetry > 1 {
                sendFinal(finalData)
            }
        default: break
        }
    }

    var connectionLabel: String? {
        expired ? "Connection lost" : reconnecting ? "Reconnecting" : nil
    }

    func disconnected() {
        guard phase != .closed, !expired else { return }
        if !started { fail("The connection closed before play began."); return }
        reconnecting = true
        disconnectedAt = disconnectedAt ?? now
    }

    private func fail(_ message: String) {
        guard phase != .closed else { return }
        if started { disconnected(); return }
        issue = message
        close()
    }

    func cancel() {
        if !started {
            send(.cancel)
            abandonLobby?()
            abandonLobby = nil
        }
        if phase == .exchanging { expired = true; resolveIfPossible() }
        close()
    }

    private func close() {
        phase = .closed
        tickTask?.cancel()
        link?.disconnect()
        link = nil
    }

}
