import Foundation
import GameKit

extension Arena {
    private var canOpenGameCenterRequest: Bool {
        switch screen {
        case .menu, .tutorial: true
        default: false
        }
    }

    func connect() {
        center.onAccount = { [weak self] player in self?.accountChanged(player) }
        center.onTurn = { [weak self] id, opened in
            guard let self, let owner = self.center.player?.id else { return }
            if opened { self.pendingRoute = (owner, id) }
            self.submit(id)
        }
        center.onChallenge = { [weak self] friend, mode in
            guard let self, self.canOpenGameCenterRequest else { return }
            self.screen = .setup(Setup(mode: mode, opponent: friend))
        }
        center.onInvite = { [weak self] invite in
            guard let self, invite.playerGroup == 3 else { return }
            self.center.pendingInvite = invite
            self.routeIfPossible()
        }
        center.connect()
    }

    func accountChanged(_ player: Player?) {
        guard let store else { return }
        let identity = player ?? .guest
        let scope = cloud.profiles.scope(identity.id)
        if identity.id != me.id || scope != store.scope {
            // Don't interrupt a guest round when initial authentication finishes.
            if me == .guest, identity != .guest, current != nil, cloud.profiles.scope(me.id) == store.scope { return }
            cloud.stop()
            if case .playing(let session) = screen { session.send(.forfeit) }
            live?.cancel()
            live = nil
            turns?.active = false
            turns = nil
            if pendingRoute?.owner != identity.id { pendingRoute = nil }
            friendProfile = nil
            historyFilter = MatchFilter()
            performanceFilter = MatchFilter()
            finding = false
            syncing = false
            networkNote = nil
            matchNotes.removeAll()
            current = nil
            // Initial authentication can finish while the player is learning.
            switch screen {
            case .tutorial: break
            default: screen = .menu
            }
            me = identity
            restore(MatchStore(container: store.container, scope: scope))
            cloud.request(self)
        }
        me = identity
        guard center.available, let accountStore = self.store else {
            turns?.active = false
            turns = nil
            return
        }
        if turns == nil {
            let gameKit = GameKitTurns(center: center, me: identity)
            let challenges = CloudKitChallenges { [weak self] in
                guard let self, self.turns?.transport === gameKit, self.turns?.active == true,
                      self.store === accountStore, self.cloud.profiles.scope(identity.id) == accountStore.scope,
                      (try? gameKit.authorize()) != nil else { return nil }
                return self.cloud.profiles.account
            }
            turns = Turns(me: identity, store: accountStore, transport: gameKit, challenges: challenges)
            Task { await sync() }
        }
    }

    func reloadRows() {
        store?.reloadRows()
    }

    func sync(_ id: String? = nil) async {
        guard let turns, turns.active, !(syncing && id == nil) else { return }
        if id == nil { syncing = true }
        defer {
            if id == nil && turns.active { syncing = false }
            if turns.active { routeIfPossible() }
        }
        do {
            var ids: [String]
            let unfinished = try turns.store.challengeWork()
            if let id { ids = [id] }
            else {
                var pending = try turns.store.records(active: true).filter(\.needsTurnRefresh).map(\.id)
                pending += unfinished
                if let route = pendingRoute, route.owner == me.id, !pending.contains(route.id) {
                    pending.insert(route.id, at: 0)
                }
                var listed: [String] = []
                do {
                    listed = try await turns.transport.ids()
                    if turns.active { networkNote = nil }
                } catch {
                    if turns.active { networkNote = error.localizedDescription }
                }
                guard turns.active else { return }
                let outbox = Set(pending)
                ids = pending + listed.filter { !outbox.contains($0) }
                if networkNote == nil {
                    let known = outbox.union(listed)
                    matchNotes = matchNotes.filter { known.contains($0.key) }
                }
            }
            for key in ids {
                guard turns.active, !Task.isCancelled else { return }
                if try turns.store.summary(key)?.archived == true && !unfinished.contains(key) {
                    matchNotes[key] = nil
                    continue
                }
                do {
                    let updated = try await turns.refresh(key)
                    guard turns.active else { return }
                    matchNotes[key] = nil
                    if let updated { try applyUpdate(updated) }
                } catch {
                    if turns.active {
                        // Delivery can succeed even if finalization or cleanup fails.
                        let saved = try? turns.store.summary(key)
                        let cleanup = saved?.archived == true && saved?.finalizationPending != true
                        let note = (error as? ChallengeError)?.errorDescription ?? (error as? MatchError)?.errorDescription
                        matchNotes[key] = cleanup ? nil : (note ?? "Match sync paused. Tap to retry.")
                        if let saved { try applyUpdate(saved) }
                    }
                }
            }
        } catch {
            if turns.active { networkNote = error.localizedDescription }
        }
    }

    func submit(_ id: String) {
        guard let turns else { return }
        Task { if self.turns === turns, turns.active { await sync(id) } }
    }

    func applyUpdate(_ record: MatchRecord) throws {
        guard record.me.id == me.id else { return }
        if current?.record.id == record.id { current = try store?.load(record.id) }
        if case .results(let visible, let board) = screen, visible.record.id == record.id {
            if let match = try store?.load(record.id) { screen = .results(match, board) }
        } else if case .turn(let id) = screen, id == record.id, record.canReview || record.archived {
            screen = .menu
            open(record)
        }
        reloadRows()
    }

    func routeIfPossible() {
        guard foreground, canOpenGameCenterRequest else { return }
        if let invite = center.pendingInvite {
            center.pendingInvite = nil
            openLive(Player(invite.sender), invitation: invite)
            return
        }
        guard let route = pendingRoute, route.owner == me.id,
              let record = try? store?.summary(route.id) else { return }
        pendingRoute = nil
        tab = .home
        // Asynchronous result review expects to return to the menu that opened it.
        if case .tutorial = screen { screen = .menu }
        open(record)
    }

    func openLive(_ friend: Player, plan: MatchPlan? = nil, board: Board? = nil, invitation: GKInvite? = nil) {
        guard center.available, let player = center.players[friend.id], let store else {
            issue = "Reconnect to Game Center and try again."
            return
        }
        guard live == nil || live?.phase == .closed else {
            issue = "Your previous live match is still exchanging results."
            return
        }
        let room = LiveRoom(me: me, friend: friend, plan: plan, board: board)
        room.start = { [weak self, weak room] game, board, time in
            guard let self, self.foreground, case .lobby(let visible) = self.screen, visible === room else { return false }
            self.play(game, board: board, start: time)
            if case .playing = self.screen { return true }
            return false
        }
        room.persist = { [weak self] match in self?.resolveLive(match, store: store) }
        room.warning = { [weak self] in self?.feedback(.warning) }
        cloud.stop()
        live = room
        screen = .lobby(room)
        Task { await room.connect(player: player, invitation: invitation) }
    }

    func open(_ record: MatchRecord) {
        if record.canReview {
            Task { await review(record) }
        } else if !record.archived {
            screen = .turn(record.id)
        }
    }

    func find(_ setup: Setup, config: GameConfig, board: Board, percentile: Double) {
        guard !finding, let turns else { return }
        finding = true
        feedback(.select)
        tab = .home
        screen = .menu
        Task {
            defer { if turns.active { finding = false } }
            do {
                let record = try await turns.create(friend: setup.opponent, config: config, board: board,
                                                    percentile: percentile, rematchID: setup.rematchID)
                guard turns.active else { return }
                reloadRows()
                if case .menu = screen, tab == .home { open(record) }
            } catch {
                if turns.active {
                    reloadRows()
                    report(error)
                }
            }
        }
    }

    func playAgain(_ record: MatchRecord, board: Board, percentile: Double) async {
        let mode = record.plan.mode
        var setup = Setup(mode: mode)
        if mode == .quick {
            setup.rematchID = record.id
        } else if mode.isFriend {
            guard let friend = record.opponent else { report(MatchError.unavailable); return }
            do { try await center.locate(friend) } catch { report(error); return }
            setup.opponent = friend
        }
        guard case .results(let visible, _) = screen, visible.record.id == record.id, !Task.isCancelled else { return }
        confirm(setup, config: record.plan.config, board: board, percentile: percentile)
    }

    func playTurn(_ id: String) async {
        guard let turns else { return }
        do {
            let (game, board) = try await turns.claim(id)
            guard foreground, case .turn(let visible) = screen, visible == id, turns.active else { return }
            play(game, board: board)
        } catch {
            if turns.active {
                report(error)
                await sync(id)
            }
        }
    }
}
