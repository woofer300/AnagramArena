import Foundation
import Observation

@Observable
final class CloudSync {
    enum Status: Equatable {
        case local, checking, synced, deferred

        var label: String {
            switch self {
            case .local: "On this device"
            case .checking: "Syncing"
            case .synced: "Up to date"
            case .deferred: "Sync paused"
            }
        }
    }

    private let transport: (any CloudTransport)?
    private let defaults: UserDefaults
    private(set) var account: String?
    private(set) var status = Status.local
    private(set) var explanation: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var again = false
    init(transport: (any CloudTransport)? = nil, defaults: UserDefaults = .standard) {
        self.transport = transport
        self.defaults = defaults
    }

    func stop() {
        task?.cancel()
        task = nil
        again = false
        if status == .checking { status = .local }
    }

    func request(_ arena: Arena, delay: Duration = .zero) {
        guard transport != nil, arena.canSyncArchive, arena.me != .guest else { return }
        guard task == nil else { again = true; return }
        task = Task { [weak self, weak arena] in
            guard let self, let arena, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled {
                    self.task = nil
                    if self.again {
                        self.again = false
                        self.request(arena, delay: .seconds(1))
                    }
                }
            }
            do {
                if delay > .zero { try await Task.sleep(for: delay) }
                try Task.checkCancellation()
                guard arena.canSyncArchive else { return }
                status = .checking
                explanation = nil
                let id = try await verifyAccount()
                guard let id, id == arena.me.id, let store = arena.store else {
                    status = .local
                    return
                }
                let owner = CloudOwner(account: id, player: arena.me.id)
                try await transfer(owner: owner, store: store, preferences: arena.preferences) { record in
                    if arena.store === store { try arena.applyUpdate(record) }
                }
                try Task.checkCancellation()
                status = .synced
            } catch {
                guard !Task.isCancelled else { return }
                status = .deferred
                explanation = error.localizedDescription
            }
        }
    }

    @discardableResult
    func verifyAccount() async throws -> String? {
        let id = try await transport?.accountID()
        try Task.checkCancellation()
        account = id
        return id
    }

    func transfer(owner: CloudOwner, store: MatchStore, preferences: Preferences,
                  updated: (MatchRecord) throws -> Void = { _ in }) async throws {
        guard let transport else { throw MatchError.unavailable }
        let cursorKey = "archive.cursor." + owner.zone
        var cursor = defaults.data(forKey: cursorKey)
        func checkOwner() throws {
            try Task.checkCancellation()
            guard account == owner.account, owner.player == store.scope,
                  store.scope == preferences.scope else { throw MatchError.invalid }
        }
        try checkOwner()
        if cursor == nil { preferences.requeueUpload() }

        func incorporate(_ items: [CloudItem]) throws {
            for item in items {
                try Task.checkCancellation()
                switch item {
                case .game(let game):
                    guard game.record.me.id == owner.player else { throw MatchError.invalid }
                    if let record = try store.incorporate(game) { try updated(record) }
                case .settings(let state):
                    preferences.incorporate(state)
                }
            }
        }

        while true {
            let page = try await transport.changes(for: owner, since: cursor)
            try checkOwner()
            if page.recreated {
                try store.requeueArchive()
                preferences.requeueUpload()
            }
            try incorporate(page.items)
            // A crash before the last save replays the page, not a partial
            // cursor. Merging a page twice is deliberately idempotent.
            cursor = page.cursor
            defaults.set(cursor, forKey: cursorKey)
            if !page.more { break }
        }

        while true {
            try checkOwner()
            let games = try store.pendingCloud()
            guard games.allSatisfy({ $0.record.me.id == owner.player }) else { throw MatchError.invalid }
            var batch = games.map(CloudItem.game)
            if preferences.needsUpload { batch.append(.settings(preferences.state)) }
            if batch.isEmpty { break }
            let saved = try await transport.save(batch, for: owner)
            try checkOwner()
            guard Set(saved.map(\.key)) == Set(batch.map(\.key)) else { throw MatchError.invalid }
            try incorporate(saved)
        }
    }
}
