import CloudKit
import Foundation
import Observation

/// The first verified iCloud account keeps the original, device-only history.
/// Subsequent accounts and signed-out play use disjoint local namespaces.
struct ArchiveProfiles {
    let defaults: UserDefaults
    private(set) var account: String?

    static func identityHint() -> Data? {
        guard let token = FileManager.default.ubiquityIdentityToken else { return nil }
        return try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false)
    }

    init(defaults: UserDefaults, hint: Data?) {
        self.defaults = defaults
        // A local hint can select an offline cache. It never authorizes a write.
        if let hint, hint == defaults.data(forKey: "archive.hint") {
            account = defaults.string(forKey: "archive.last")
        }
    }

    mutating func verify(_ id: String?, hint: Data?) {
        account = id
        if let id, defaults.string(forKey: "archive.original") == nil {
            defaults.set(id, forKey: "archive.original")
        }
        defaults.set(id, forKey: "archive.last")
        defaults.set(id == nil ? nil : hint, forKey: "archive.hint")
    }

    func scope(_ player: String) -> String {
        guard let original = defaults.string(forKey: "archive.original") else { return player }
        guard let account else { return "device-only:\(player)" }
        return original == account ? player : "\(CloudOwner(account: account, player: player).zone):\(player)"
    }
}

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

    private let transport: any CloudTransport
    private(set) var profiles: ArchiveProfiles
    private(set) var status = Status.local
    private(set) var explanation: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var again = false
    @ObservationIgnored private var retryAt = Date.distantPast

    init(transport: any CloudTransport = CloudKitHistory(), defaults: UserDefaults = .standard) {
        self.transport = transport
        profiles = ArchiveProfiles(defaults: defaults, hint: ArchiveProfiles.identityHint())
    }

    func stop(accountChange: Bool = false) {
        task?.cancel()
        task = nil
        again = false
        if status == .checking || accountChange { status = .local }
        if accountChange {
            profiles.verify(nil, hint: nil)
            retryAt = .distantPast
            explanation = nil
        }
    }

    func request(_ arena: Arena, delay: Duration = .zero) {
        guard arena.canSyncArchive else { return }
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
                let wait = max(delay, .seconds(max(0, retryAt.timeIntervalSinceNow)))
                if wait > .zero { try await Task.sleep(for: wait) }
                try Task.checkCancellation()
                guard arena.canSyncArchive else { return }
                status = .checking
                explanation = nil
                let id = try await verifyAccount()
                if profiles.scope(arena.me.id) != arena.store?.scope {
                    arena.accountChanged(arena.center.player)
                    return
                }
                guard let id, let store = arena.store else {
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
                if let wait = (error as? CKError)?.retryAfterSeconds {
                    retryAt = Date.now.addingTimeInterval(wait)
                }
            }
        }
    }

    @discardableResult
    func verifyAccount() async throws -> String? {
        let id = try await transport.accountID()
        try Task.checkCancellation()
        profiles.verify(id, hint: ArchiveProfiles.identityHint())
        return id
    }

    func transfer(owner: CloudOwner, store: MatchStore, preferences: Preferences,
                  updated: (MatchRecord) throws -> Void = { _ in }) async throws {
        let defaults = profiles.defaults
        let cursorKey = "archive.cursor." + owner.zone
        var cursor = defaults.data(forKey: cursorKey)
        func checkOwner() throws {
            try Task.checkCancellation()
            guard profiles.account == owner.account, profiles.scope(owner.player) == store.scope,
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
