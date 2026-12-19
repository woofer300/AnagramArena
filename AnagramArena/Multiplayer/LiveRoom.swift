import Foundation
import GameKit
import Observation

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
    private let origin = ContinuousClock.now
    private var now: Double { (ContinuousClock.now - origin) / .seconds(1) }
    private var board: Board?
    private var link: GKMatch?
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

    init(me: Player, friend: Player, plan: MatchPlan? = nil, board: Board? = nil) {
        self.me = me
        self.friend = friend
        self.plan = plan
        self.board = board
        host = plan != nil
    }

    func connect(player: GKPlayer, invitation: GKInvite?) async {
        let maker = GKMatchmaker.shared()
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
                request.recipientResponseHandler = { [weak self] _, response in
                    guard response != .accepted else { return }
                    Task { @MainActor in self?.fail("The live invitation wasn\u{2019}t accepted.") }
                }
                match = try await maker.findMatch(for: request)
            }
            guard phase == .connecting else { match.disconnect(); return }
            link = match
            match.delegate = self
            connectedIfReady()
            tickTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    guard let self else { return }
                    self.tick()
                }
            }
        } catch { fail(error.localizedDescription) }
    }

    private func connectedIfReady() {
        guard let link, link.expectedPlayerCount == 0, !link.players.isEmpty else { return }
        guard link.players.count == 1, link.players[0].gamePlayerID == friend.id else {
            fail("This connection isn\u{2019}t with the invited friend.")
            return
        }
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
        case .ready where phase == .ready:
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
            countdown(at: scheduled)
        case .go where !host && phase == .syncing:
            guard let scheduled, scheduled - now >= 2.9 else { throw MatchError.invalid }
            countdown(at: scheduled)
        case .progress(let update) where started && remote == nil:
            if update.follows(progress, plan: plan) { progress = update }
        case .result(let data) where started || phase == .countdown:
            // The peer may have forfeited. Never publish its words until our
            // own round has ended; keep playing on the original deadline.
            if remote == nil {
                let received = try MatchWire.decode(SharedRound.self, from: data)
                remote = try received.checked(plan: plan, board: board)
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

    private func countdown(at stamp: Double) {
        guard phase == .syncing else { return }
        phase = .countdown
        let instant = origin + .seconds(stamp)
        Task { [weak self] in
            do {
                for count in (1...3).reversed() {
                    try await Task.sleep(until: instant - .seconds(count), clock: .continuous)
                    guard self?.phase == .countdown else { return }
                    self?.remaining = count
                    self?.warning?()
                }
                try await Task.sleep(until: instant, clock: .continuous)
                self?.begin(at: instant)
            } catch { self?.fail(error.localizedDescription) }
        }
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
        guard phase == .playing else { return }
        sequence += 1
        sent = LiveProgress(sequence: sequence, score: score, count: count)
        send(.progress(sent))
        lastProgress = now
    }

    func finish(_ game: SavedMatch) {
        guard game.record.id == plan?.id, let local = game.record.local, own == nil else { return }
        phase = .exchanging
        own = game
        if !expired {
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

    private func resolveIfPossible() {
        guard var game = own, let local = game.record.local, phase == .exchanging,
              expired || (acknowledged && remote != nil) else { return }
        if let remote {
            do {
                try game.record.resolve(other: remote.result, at: max(local.finish, remote.result.finish))
                game.detail.rivalTape = remote.tape
                game.record.deliveryUnconfirmed = !acknowledged
            } catch { game.record.phase = .interrupted }
        } else {
            game.record.phase = .interrupted
        }
        persist?(game)
        // Leave the channel alive briefly for a duplicate final and its ACK.
        phase = .closed
        tickTask?.cancel()
        let channel = link
        Task {
            try? await Task.sleep(for: .seconds(2))
            channel?.disconnect()
        }
    }

    private func tick() {
        switch phase {
        case .connecting, .checking:
            if now > 90 { fail("Your friend didn\u{2019}t connect. Try a new invitation.") }
            if host, phase == .checking, let plan, now - lastRetry > 1 {
                lastRetry = now
                send(.plan(plan))
            }
        case .syncing:
            if now - syncingAt > 12 { fail("The connection is too slow for a synchronized start.") }
        case .playing, .exchanging:
            if let disconnectedAt, now - disconnectedAt > 8 {
                expired = true
                reconnecting = false
                link?.disconnect()
                link = nil
            }
            if phase == .playing, now - lastProgress > 1, !expired {
                lastProgress = now
                send(.progress(sent))
            }
            if phase == .exchanging, let scheduled, let plan {
                if now > scheduled + Double(plan.config.seconds) + 12 { expired = true }
                if !acknowledged, !expired, let finalData, now - lastRetry > 1 { sendFinal(finalData) }
                resolveIfPossible()
            }
        default: break
        }
    }

    var connectionLabel: String? {
        expired ? "Connection lost" : reconnecting ? "Reconnecting" : nil
    }

    private func disconnected() {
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
        close()
    }

    private func close() {
        if phase == .connecting { GKMatchmaker.shared().cancel() }
        phase = .closed
        tickTask?.cancel()
        link?.disconnect()
        link = nil
    }

    nonisolated func match(_ match: GKMatch, didReceive data: Data, fromRemotePlayer player: GKPlayer) {
        Task { @MainActor in
            guard match === self.link, player.gamePlayerID == self.friend.id else { return }
            do { try await self.receive(LivePacket.decode(data)) }
            catch { self.fail(error.localizedDescription) }
        }
    }

    nonisolated func match(_ match: GKMatch, player: GKPlayer, didChange state: GKPlayerConnectionState) {
        Task { @MainActor in
            guard match === self.link, player.gamePlayerID == self.friend.id else { return }
            if state == .connected { self.connectedIfReady() }
            if state == .disconnected { self.disconnected() }
        }
    }

    nonisolated func match(_ match: GKMatch, didFailWithError error: Error?) {
        Task { @MainActor in if match === self.link { self.disconnected() } }
    }

    nonisolated func match(_ match: GKMatch, shouldReinviteDisconnectedPlayer player: GKPlayer) -> Bool { true }
}
