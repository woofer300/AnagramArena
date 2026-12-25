import AuthenticationServices
import Foundation
import Observation

nonisolated struct Contacts: Codable, Equatable, Sendable {
    var friends: [Player] = []
    var sent: [Player] = []
    var received: [Player] = []
    var blocked: [Player] = []
}

nonisolated enum FriendLink {
    static var site: URL? {
        let configured = Bundle.main.object(forInfoDictionaryKey: "ArenaWebHost") as? String
        #if DEBUG
        guard let host = ProcessInfo.processInfo.environment["ARENA_WEB_HOST"] ?? configured else { return nil }
        #else
        guard let host = configured, !host.hasSuffix(".example") else { return nil }
        #endif
        guard !host.isEmpty, let url = URL(string: "https://\(host)/invite/"), url.host == host else { return nil }
        return url
    }

    // Browsers omit the fragment when requesting the static fallback page.
    static func token(in url: URL) -> String? {
        guard let site, url.scheme == "https", url.host == site.host, url.port == nil,
              url.path == site.path, let token = url.fragment, token.utf8.count == 43,
              token.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                  || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        return token
    }

    static func resolve(_ token: String, using api: ArenaAPI) async throws -> Player {
        try await api.call("friend-link/resolve", method: "POST", body: ["token": token])
    }
}

@Observable
final class ArenaAccount {
    enum Friends: Equatable {
        case unloaded, loaded([Player]), failed(String)
    }

    private let service: ArenaAPI
    private let vault: SessionVault
    private(set) var session: ArenaSession?
    private(set) var player: Player?
    private(set) var friends = Friends.unloaded
    private(set) var contacts = Contacts()
    private(set) var working = false
    var authNote: String?
    var onAccount: ((Player?) -> Void)?
    @ObservationIgnored private var friendsTask: Task<Bool, Never>?
    @ObservationIgnored private var validating = false
    var available: Bool { player != nil }
    var api: ArenaAPI? { session.map { service.authenticated($0.token) } }

    init(service: ArenaAPI = ArenaAPI()) {
        self.service = service
        vault = SessionVault(root: service.root)
    }

    func restoreSession() {
        session = vault.load()
        updateAccount(session?.profile.player)
    }

    private func install(_ next: ArenaSession?) throws {
        try vault.store(next)
        session = next
        authNote = nil
        updateAccount(next?.profile.player)
        onAccount?(player)
    }

    func updateAccount(_ identity: Player?) {
        if player?.id != identity?.id {
            friendsTask?.cancel()
            friendsTask = nil
            contacts = Contacts()
            friends = .unloaded
        }
        player = identity
    }

    func authorize(_ result: Result<ASAuthorization, Error>, with request: AppleAuthorization, deleting: Bool) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            guard let credential = try result.get().credential as? ASAuthorizationAppleIDCredential else {
                throw MatchError.unavailable
            }
            let body = try request.payload(credential, deleting: deleting)
            if deleting {
                guard let api, credential.user == session?.appleUser else {
                    throw ServiceError(status: 403, message: "Use the same Apple Account.")
                }
                try await api.change("me", method: "DELETE", body: body)
                try install(nil)
            } else {
                let login: LoginResponse = try await service.call("auth/apple", method: "POST", body: body)
                try install(ArenaSession(token: login.token, appleUser: credential.user, profile: login.player))
            }
        } catch let error as ASAuthorizationError where error.code == .canceled {
            authNote = nil
        } catch { authNote = error.localizedDescription }
    }

    func choose(_ name: String) async {
        guard !working, var next = session, let api else { return }
        working = true
        defer { working = false }
        do {
            let profile: AccountProfile = try await api.call("me", method: "PATCH", body: ["name": name])
            guard session == next, profile.id == next.profile.id else { return }
            next.profile = profile
            try install(next)
        } catch { authNote = error.localizedDescription }
    }

    func signOut() {
        let previous = api
        do { try install(nil) }
        catch { authNote = error.localizedDescription; return }
        Task { try? await previous?.change("auth/logout") }
    }

    func refresh() async {
        guard !validating, !working, let saved = session, let api else { return }
        validating = true
        defer { validating = false }
        do {
            let state = try await ASAuthorizationAppleIDProvider().credentialState(forUserID: saved.appleUser)
            guard session == saved else { return }
            if state == .revoked || state == .notFound { signOut(); return }
            let profile: AccountProfile = try await api.call("auth/refresh", method: "POST")
            guard session == saved, profile.id == saved.profile.id else { return }
            if saved.profile != profile {
                var updated = saved
                updated.profile = profile
                try install(updated)
            }
        } catch let failure as ServiceError where failure.status == 401 {
            if session == saved { signOut(); authNote = failure.message }
        } catch {
            // Offline is not a revocation. Keep the signed-in local profile.
        }
    }

    @discardableResult
    func loadFriends() async -> Bool {
        guard let api else { return false }
        return await loadFriends {
            let page: Contacts = try await api.call("friends")
            try Task.checkCancellation()
            guard api.token == self.session?.token else { throw CancellationError() }
            self.contacts = page
            return page.friends
        }
    }

    // The UI can keep cached rows during an outage, but a notification may
    // only navigate after a successful read for the current account.
    @discardableResult
    func loadFriends(using fetch: @escaping @MainActor () async throws -> [Player]) async -> Bool {
        guard available else { return false }
        if let friendsTask { return await friendsTask.value }
        let task = Task {
            defer { if !Task.isCancelled { friendsTask = nil } }
            do {
                try Task.checkCancellation()
                let list = try await fetch()
                try Task.checkCancellation()
                contacts.friends = list
                friends = .loaded(list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
                return true
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return false }
                if (error as? ServiceError)?.status == 401 {
                    contacts = Contacts()
                } else if case .loaded = friends { return false }
                friends = .failed(error.localizedDescription)
                return false
            }
        }
        friendsTask = task
        return await task.value
    }

    func change(_ path: String, method: String) async throws {
        guard let api else { throw MatchError.unavailable }
        try await api.change(path, method: method)
        guard api.token == session?.token else { throw CancellationError() }
        friendsTask?.cancel()
        friendsTask = nil
        await loadFriends()
    }

    func shareLink() async throws -> URL {
        nonisolated struct Link: Decodable, Sendable { let token: String }
        guard let api, let site = FriendLink.site else {
            throw ServiceError(status: 0, message: "Friend links aren't configured in this build.")
        }
        let link: Link = try await api.call("friend-link", method: "POST")
        guard api.token == session?.token,
              let url = URL(string: site.absoluteString + "#" + link.token),
              FriendLink.token(in: url) == link.token else { throw MatchError.invalid }
        return url
    }
}
