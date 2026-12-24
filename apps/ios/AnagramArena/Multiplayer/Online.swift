import Foundation

extension Arena {
    func connect() {
        center.onAccount = { [weak self] player in self?.accountChanged(player) }
        accountChanged(center.player)
    }

    func accountChanged(_ player: Player?) {
        guard let store else { return }
        let identity = player ?? .guest
        if identity.id != me.id || identity.id != store.scope {
            // A background credential check must never end a local game.
            if case .playing = screen { return }
            cloud.stop()
            cloud = CloudSync()
            live?.cancel()
            live = nil
            turns?.active = false
            turns = nil
            if pendingRoute?.owner != identity.id { pendingRoute = nil }
            if me != .guest { pendingFriends = false; pendingFriendLink = nil }
            friendProfile = nil
            historyFilter = MatchFilter()
            performanceFilter = MatchFilter()
            finding = false
            syncing = false
            networkNote = nil
            matchNotes.removeAll()
            current = nil
            switch screen {
            case .tutorial: break
            default: screen = .menu
            }
            me = identity
            restore(MatchStore(container: store.container, scope: identity.id))
        }
        me = identity
        guard center.available, let api = center.api, let accountStore = self.store else { return }
        if turns == nil {
            cloud = CloudSync(transport: HistoryService(api: api, player: identity.id))
            turns = Turns(me: identity, store: accountStore, transport: MatchAPI(api: api))
            cloud.request(self)
            Task { await sync() }
        }
        routeIfPossible()
    }

    func reloadRows() { store?.reloadRows() }

    func sync(_ id: String? = nil) async {
        guard let turns, turns.active, !(syncing && id == nil) else { return }
        if id == nil { syncing = true }
        defer {
            if id == nil && turns.active { syncing = false }
            if turns.active { routeIfPossible() }
        }
        func refresh(_ key: String) async throws {
            guard turns.active, !Task.isCancelled else { throw CancellationError() }
            if try turns.store.summary(key)?.archived == true { return }
            do {
                let updated = try await turns.refresh(key)
                guard turns.active else { return }
                matchNotes[key] = nil
                if let updated { try applyUpdate(updated) }
            } catch {
                if turns.active { matchNotes[key] = "Match sync paused. Tap to retry." }
                throw error
            }
        }
        do {
            if let id {
                try await refresh(id)
                return
            }
            // A failed outbox item shouldn't block unrelated invitations.
            var pending = try turns.store.records(active: true).filter(\.needsTurnRefresh).map(\.id)
            if let route = pendingRoute, route.owner == me.id { pending.insert(route.id, at: 0) }
            for key in Set(pending) { try? await refresh(key) }
            let key = "arena.matches." + me.id
            var cursor = UserDefaults.standard.integer(forKey: key)
            while turns.active && !Task.isCancelled {
                let page = try await turns.transport.changes(after: cursor)
                guard page.cursor >= cursor, !page.more || page.cursor > cursor else { throw MatchError.invalid }
                var failed = false
                for id in page.ids {
                    do { try await refresh(id) } catch { failed = true }
                }
                guard turns.active, !Task.isCancelled else { return }
                if failed { break }
                cursor = page.cursor
                UserDefaults.standard.set(cursor, forKey: key)
                if !page.more { break }
            }
            if turns.active { networkNote = nil }
        } catch {
            if turns.active && id == nil && !Task.isCancelled { networkNote = error.localizedDescription }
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
        guard foreground else { return }
        switch screen {
        case .menu, .tutorial: break
        default: return
        }
        if pendingFriends {
            pendingFriends = false
            screen = .menu
            tab = .friends
            friendProfile = nil
            return
        }
        guard let route = pendingRoute, route.owner == me.id,
              let record = try? store?.summary(route.id) else { return }
        pendingRoute = nil
        tab = .home
        if case .tutorial = screen { screen = .menu }
        open(record)
    }

    func open(_ record: MatchRecord) {
        if record.canReview {
            Task { await review(record) }
        } else if !record.archived {
            screen = .turn(record.id)
        }
    }

    func find(_ setup: Setup, config: GameConfig, board: Board, rank: Int) {
        guard !finding, let turns else { return }
        finding = true
        feedback(.select)
        tab = .home
        screen = .menu
        Task {
            defer { if turns.active { finding = false } }
            do {
                let record = try await turns.create(friend: setup.opponent, config: config, board: board,
                                                    rank: rank, rematchID: setup.rematchID, live: setup.mode == .live)
                guard turns.active else { return }
                reloadRows()
                if case .menu = screen, tab == .home {
                    open(record)
                    if setup.mode == .live { await playTurn(record.id) }
                }
            } catch {
                if turns.active { reloadRows(); report(error) }
            }
        }
    }

    func playAgain(_ record: MatchRecord, board: Board, rank: Int) async {
        let mode = record.plan.mode
        var setup = Setup(mode: mode)
        if mode == .quick {
            setup.rematchID = record.id
        } else if mode.isFriend {
            guard let friend = record.opponent else { report(MatchError.unavailable); return }
            setup.opponent = friend
        }
        guard case .results(let visible, _) = screen, visible.record.id == record.id, !Task.isCancelled else { return }
        confirm(setup, config: record.plan.config, board: board, rank: rank)
    }

    func playTurn(_ id: String) async {
        guard let turns else { return }
        do {
            let (game, board) = try await turns.claim(id)
            guard foreground, case .turn(let visible) = screen, visible == id, turns.active else { return }
            if game.record.plan.mode == .live { try openLive(game, board: board) }
            else { play(game, board: board) }
        } catch {
            if turns.active { report(error); await sync(id) }
        }
    }

    private func openLive(_ game: SavedMatch, board: Board) throws {
        guard let api = center.api, let store, let friend = game.record.opponent,
              let attempt = game.record.claimID, live == nil || live?.phase == .closed else { throw MatchError.unavailable }
        let host = game.record.hostID == me.id
        let channel = try LiveSocket(api: api, id: game.record.id, attempt: attempt)
        let room = LiveRoom(me: me, friend: friend, plan: host ? game.record.plan : nil, board: host ? board : nil)
        room.start = { [weak self, weak room] incoming, board, time in
            guard let self, self.foreground, self.store === store, game.record.plan == incoming.record.plan,
                  case .lobby(let visible) = self.screen, visible === room else { return false }
            self.play(game, board: board, start: time)
            if case .playing = self.screen { return true }
            return false
        }
        room.persist = { [weak self] match in self?.resolveLive(match, store: store) }
        room.warning = { [weak self] in self?.feedback(.warning) }
        cloud.stop()
        live = room
        screen = .lobby(room)
        room.connect(channel)
    }
}
