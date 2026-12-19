import Foundation
import GameKit
import Observation
import Synchronization

@MainActor
protocol LiveChannel: AnyObject {
    func sendData(toAllPlayers data: Data, with mode: GKMatch.SendDataMode) throws
    func disconnect()
}

extension GKMatch: LiveChannel {}

@Observable
final class LiveRoom: NSObject, GKMatchDelegate {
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
    // GameKit asks for a synchronous decision on its delegate queue.
    private nonisolated let allowReinvite = Mutex(false)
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

    func connect(player: GKPlayer, invitation: GKInvite?) async {
        guard phase == .connecting, player.gamePlayerID == friend.id else { return }
        let maker = GKMatchmaker.shared()
        tickTask = Task { [weak self] in
            while !Task.isCancelled, let next = self?.nextTick {
                do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
                self?.tick()
            }
        }
        do {
            let match: GKMatch
            if let invitation {
                match = try await maker.match(for: invitation)
            } else {
                let request = GKMatchRequest()
                request.minPlayers = 2
                request.maxPlayers = 2
                request.recipients = [player]
                request.playerGroup = 3
                request.inviteMessage = "Join a live Anagram Arena match."
                request.recipientResponseHandler = { [weak self] _, response in
                    guard response != .accepted else { return }
                    Task { @MainActor in self?.fail("The live invitation wasn\u{2019}t accepted.") }
                }
                match = try await maker.findMatch(for: request)
            }
            guard phase == .connecting else { match.disconnect(); return }
            link = match
            match.delegate = self
            connectedIfReady(match)
        } catch { fail(error.localizedDescription) }
    }

    private func connectedIfReady(_ match: GKMatch) {
        guard match.expectedPlayerCount == 0, !match.players.isEmpty else { return }
        guard match.players.count == 1, match.players[0].gamePlayerID == friend.id else {
            fail("This connection isn\u{2019}t with the invited friend.")
            return
        }
        if phase == .connecting { GKMatchmaker.shared().finishMatchmaking(for: match) }
        connected(match)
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
            send(.progress(sent))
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
            try link.sendData(toAllPlayers: packet.encoded(), with: packet.limit == 1_000 ? .unreliable : .reliable)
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
            try link?.sendData(toAllPlayers: receipt, with: .reliable)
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
        allowReinvite.withLock { $0 = true }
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
        do { try link?.sendData(toAllPlayers: data, with: .reliable) }
        catch { disconnected() }
    }

    // GameKit callbacks can run before the first timer tick after suspension.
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
        allowReinvite.withLock { $0 = false }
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
        allowReinvite.withLock { $0 = false }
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
            if phase == .playing, now - lastProgress > 1 {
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
        if !started { send(.cancel) }
        if phase == .exchanging { expired = true; resolveIfPossible() }
        close()
    }

    private func close() {
        if phase == .connecting { GKMatchmaker.shared().cancel() }
        allowReinvite.withLock { $0 = false }
        phase = .closed
        tickTask?.cancel()
        link?.disconnect()
        link = nil
    }

    nonisolated func match(_ match: GKMatch, didReceive data: Data, fromRemotePlayer player: GKPlayer) {
        Task { @MainActor in
            await self.receive(data, from: player.gamePlayerID, via: match)
        }
    }

    nonisolated func match(_ match: GKMatch, player: GKPlayer, didChange state: GKPlayerConnectionState) {
        Task { @MainActor in
            guard match === self.link, player.gamePlayerID == self.friend.id else { return }
            if state == .connected { self.connectedIfReady(match) }
            if state == .disconnected { self.disconnected() }
        }
    }

    nonisolated func match(_ match: GKMatch, didFailWithError error: Error?) {
        Task { @MainActor in if match === self.link { self.disconnected() } }
    }

    nonisolated func match(_ match: GKMatch, shouldReinviteDisconnectedPlayer player: GKPlayer) -> Bool {
        player.gamePlayerID == friend.id && allowReinvite.withLock { $0 }
    }
}
