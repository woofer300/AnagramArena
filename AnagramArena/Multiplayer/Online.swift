import Foundation

extension Arena {
    func connect() {
        center.onAccount = { [weak self] player in self?.accountChanged(player) }
        center.onTurn = { [weak self] id, opened in
            guard let self else { return }
            if opened { self.pendingRoute = id }
            Task { await self.sync(id) }
        }
        center.onChallenge = { [weak self] friend, mode in
            guard let self, case .menu = self.screen, mode == .friend else { return }
            self.screen = .setup(Setup(mode: mode, opponent: friend))
        }
        center.connect()
    }

    func accountChanged(_ player: Player?) {
        guard let store else { return }
        let identity = player ?? .guest
        if identity.id != me.id {
            // Don't interrupt a guest round when initial authentication finishes.
            if me == .guest, current != nil { return }
            if case .playing(let session) = screen { session.send(.forfeit) }
            turns?.active = false
            turns = nil
            pendingRoute = nil
            activeMatches = []
            finding = false
            syncing = false
            networkNote = nil
            current = nil
            if me != .guest { screen = .menu }
            me = identity
            let newStore = MatchStore(container: store.container, scope: identity.id)
            self.store = newStore
            do { try newStore.recoverUnfinished() } catch { report(error) }
        }
        me = identity
        guard center.available, let accountStore = self.store else {
            turns?.active = false
            turns = nil
            return
        }
        if turns == nil {
            turns = Turns(me: identity, store: accountStore, transport: GameKitTurns(center: center, me: identity))
            Task { await sync() }
        }
    }

    func reloadRows() {
        do { activeMatches = try store?.records(active: true) ?? [] }
        catch { report(error) }
    }

    func sync(_ id: String? = nil) async {
        guard let turns, turns.active, !(syncing && id == nil) else { return }
        if id == nil { syncing = true }
        defer {
            if id == nil && turns.active { syncing = false }
            if turns.active { routeIfPossible() }
        }
        do {
            let ids: [String]
            if let id { ids = [id] }
            else {
                ids = try await turns.transport.ids()
                networkNote = nil
            }
            for key in ids {
                guard turns.active, !Task.isCancelled else { return }
                if try turns.store.summary(key)?.archived == true { continue }
                do {
                    if let updated = try await turns.refresh(key), turns.active {
                        try applyUpdate(updated)
                    }
                } catch {
                    if turns.active { networkNote = error.localizedDescription }
                }
            }
        } catch {
            if turns.active { networkNote = error.localizedDescription }
        }
    }

    func submit(_ id: String) {
        Task { await sync(id) }
    }

    func applyUpdate(_ record: MatchRecord) throws {
        guard record.me.id == me.id else { return }
        if current?.record.id == record.id { current = try store?.load(record.id) }
        if case .results(let visible, let board) = screen, visible.record.id == record.id {
            if let match = try store?.load(record.id) { screen = .results(match, board) }
        } else if case .turn(let id) = screen, id == record.id, record.canReview {
            screen = .menu
            open(record)
        }
        reloadRows()
    }

    func routeIfPossible() {
        guard foreground, case .menu = screen, let id = pendingRoute,
              let record = try? store?.summary(id) else { return }
        pendingRoute = nil
        tab = .home
        open(record)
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
                let record = try await turns.create(friend: setup.opponent, config: config,
                                                    board: board, percentile: percentile)
                guard turns.active else { return }
                reloadRows()
                if case .menu = screen, tab == .home { open(record) }
            } catch {
                if turns.active { report(error) }
            }
        }
    }

    func playTurn(_ id: String) async {
        guard let turns else { return }
        do {
            let (game, board) = try await turns.claim(id)
            guard foreground, case .turn(let visible) = screen, visible == id, turns.active else { return }
            play(game, board: board)
        } catch {
            if turns.active { report(error) }
        }
    }
}
