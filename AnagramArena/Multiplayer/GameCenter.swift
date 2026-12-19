import Foundation
import GameKit
import SwiftUI
import UIKit

extension Player {
    init(_ player: GKPlayer, id: String) {
        self.init(id: id, name: player.alias.isEmpty ? player.displayName : player.alias)
    }

    init(_ player: GKPlayer) { self.init(player, id: player.gamePlayerID) }
}

struct SignInSheet: Identifiable, UIViewControllerRepresentable {
    let id = UUID()
    let controller: UIViewController
    func makeUIViewController(context: Context) -> UIViewController { controller }
    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}

@Observable
final class GameCenter: NSObject, GKLocalPlayerListener {
    private(set) var player: Player?
    private(set) var restricted = false
    private(set) var friends: [Player] = []
    private(set) var friendsNote: String?
    private(set) var loadingFriends = false
    private(set) var authNote: String?
    private(set) var players: [String: GKPlayer] = [:]
    private let photos = NSCache<NSString, UIImage>()
    private var authUI: UIViewController?
    private var requested = false
    private var installed = false
    var sheet: SignInSheet?
    var onAccount: ((Player?) -> Void)?
    var onTurn: ((String, Bool) -> Void)?
    var onInvite: ((GKInvite) -> Void)?
    var pendingInvite: GKInvite?
    var onChallenge: ((Player, GameMode) -> Void)?
    var available: Bool { player != nil && !restricted }

    func connect() {
        guard !installed else { return }
        installed = true
        GKLocalPlayer.local.authenticateHandler = { [weak self] controller, error in
            Task { @MainActor in
                self?.authenticated(controller, error: error)
            }
        }
    }

    private func authenticated(_ controller: UIViewController?, error: Error?) {
        let local = GKLocalPlayer.local
        authUI = controller
        if let controller {
            if requested { sheet = SignInSheet(controller: controller) }
            authNote = nil
        } else {
            requested = false
            sheet = nil
            if let code = (error as? GKError)?.code, [.notAuthenticated, .invalidCredentials, .cancelled].contains(code) {
                authNote = "If sign-in doesn\u{2019}t open, check Game Center in Settings."
            } else {
                authNote = error?.localizedDescription
            }
        }
        let identity = local.isAuthenticated ? Player(local) : nil
        restricted = local.isAuthenticated && local.isMultiplayerGamingRestricted
        if identity?.id != player?.id {
            if player != nil { local.unregisterListener(self) }
            players.removeAll()
            pendingInvite = nil
            photos.removeAllObjects()
            friends.removeAll()
            loadingFriends = false
            friendsNote = nil
            if let identity {
                players[identity.id] = local
                local.register(self)
            }
        }
        player = identity
        onAccount?(identity)
    }

    func signIn() {
        requested = true
        if let authUI {
            sheet = SignInSheet(controller: authUI)
        } else if player == nil {
            installed = false
            connect()
        }
    }

    func profile() {
        GKAccessPoint.shared.trigger(player: GKLocalPlayer.local) {}
    }

    func manageFriends() {
        GKAccessPoint.shared.triggerForFriending { [weak self] in
            Task { @MainActor in await self?.loadFriends() }
        }
    }

    func loadFriends() async {
        guard let owner = player, !loadingFriends else { return }
        loadingFriends = true
        defer { if player?.id == owner.id { loadingFriends = false } }
        do {
            let local = GKLocalPlayer.local
            let status = try await local.loadFriendsAuthorizationStatus()
            guard player == owner else { return }
            if status == .denied || status == .restricted {
                friends = []
                friendsNote = status == .denied
                    ? "Allow friends list access in Game Center settings to find friends here."
                    : "This account can\u{2019}t share its Game Center friends list."
                return
            }
            let list = try await local.loadFriends()
            guard owner == player else { return }
            for friend in list { remember(friend) }
            friends = list.map(Player.init).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            friendsNote = nil
        } catch {
            if owner == player { friendsNote = error.localizedDescription }
        }
    }

    func remember(_ player: GKPlayer, as key: String? = nil) {
        let id = key ?? player.gamePlayerID
        if players[id] !== player { players[id] = player }
    }

    func photo(for id: String) async -> UIImage? {
        if let image = photos.object(forKey: id as NSString) { return image }
        guard let source = players[id], let image = try? await source.loadPhoto(for: .small),
              players[id] === source else { return nil }
        photos.setObject(image, forKey: id as NSString)
        return image
    }

    func locate(_ friend: Player) async throws {
        if players[friend.id] != nil { return }
        let owner = player
        let found = try await GKLocalPlayer.local.loadFriends(identifiedBy: [friend.id])
        guard owner == player, let player = found.first(where: { $0.gamePlayerID == friend.id })
        else { throw MatchError.unavailable }
        remember(player)
    }

    nonisolated func player(_ player: GKPlayer, receivedTurnEventFor match: GKTurnBasedMatch, didBecomeActive: Bool) {
        Task { @MainActor in
            guard player.gamePlayerID == self.player?.id else { return }
            self.onTurn?(match.matchID, didBecomeActive)
        }
    }

    nonisolated func player(_ player: GKPlayer, matchEnded match: GKTurnBasedMatch) {
        Task { @MainActor in
            guard player.gamePlayerID == self.player?.id else { return }
            self.onTurn?(match.matchID, false)
        }
    }

    nonisolated func player(_ player: GKPlayer, didAccept invite: GKInvite) {
        Task { @MainActor in
            guard player.gamePlayerID == self.player?.id else { return }
            self.remember(invite.sender)
            self.onInvite?(invite)
        }
    }

    nonisolated func player(_ player: GKPlayer, didRequestMatchWithRecipients recipients: [GKPlayer]) {
        Task { @MainActor in
            guard player.gamePlayerID == self.player?.id else { return }
            self.challenge(recipients, mode: .live)
        }
    }

    nonisolated func player(_ player: GKPlayer, didRequestMatchWithOtherPlayers recipients: [GKPlayer]) {
        Task { @MainActor in
            guard player.gamePlayerID == self.player?.id else { return }
            self.challenge(recipients, mode: .friend)
        }
    }

    private func challenge(_ recipients: [GKPlayer], mode: GameMode) {
        guard available, recipients.count == 1, let friend = recipients.first else { return }
        remember(friend)
        onChallenge?(Player(friend), mode)
    }
}

final class GameKitTurns: TurnTransport {
    private let center: GameCenter
    private let me: Player
    private var matches: [String: GKTurnBasedMatch] = [:]

    init(center: GameCenter, me: Player) {
        self.center = center
        self.me = me
    }

    private func authorize() throws {
        guard center.available, center.player?.id == me.id, GKLocalPlayer.local.isAuthenticated,
              GKLocalPlayer.local.gamePlayerID == me.id else { throw MatchError.unavailable }
    }

    func find(friend: Player?) async throws -> TurnSnapshot {
        try authorize()
        let request = GKMatchRequest()
        request.minPlayers = 2
        request.maxPlayers = 2
        request.playerGroup = friend == nil ? 1 : 2
        if let friend {
            guard let player = center.players[friend.id] else { throw MatchError.unavailable }
            request.recipients = [player]
            request.inviteMessage = "Take the first turn in an Anagram Arena challenge."
        }
        let match = try await GKTurnBasedMatch.find(for: request)
        return try await snapshot(match)
    }

    func ids() async throws -> [String] {
        try authorize()
        let matches = try await GKTurnBasedMatch.loadMatches()
        try authorize()
        // Archived matches skip the data fetch, but their participants can
        // still provide a profile picture for History and Results.
        for match in matches where match.status == .ended {
            for participant in match.participants {
                if let player = participant.player, player.gamePlayerID != me.id {
                    _ = opponent(player, in: match)
                }
            }
        }
        return matches.map(\.matchID)
    }

    private func opponent(_ player: GKPlayer, in match: GKTurnBasedMatch) -> Player {
        let id = player.scopedIDsArePersistent() ? player.gamePlayerID : "match:\(match.matchID)"
        center.remember(player, as: id)
        return Player(player, id: id)
    }

    func rematch(_ id: String) async throws -> TurnSnapshot {
        try authorize()
        let previous = try await GKTurnBasedMatch.load(withID: id)
        try authorize()
        return try await snapshot(previous.rematch())
    }

    func fetch(_ id: String) async throws -> TurnSnapshot {
        try authorize()
        let match = try await GKTurnBasedMatch.load(withID: id)
        return try await snapshot(match)
    }

    func accept(_ id: String) async throws -> TurnSnapshot {
        try authorize()
        guard let match = matches[id] else { throw MatchError.unavailable }
        return try await snapshot(match.acceptInvite())
    }

    private func snapshot(_ match: GKTurnBasedMatch) async throws -> TurnSnapshot {
        let data = try await match.loadMatchData()
        try authorize()
        guard match.participants.count == 2,
              let seat = match.participants.firstIndex(where: { $0.player?.gamePlayerID == me.id })
        else { throw MatchError.invalid }
        let local = match.participants[seat]
        let other = match.participants[1 - seat]
        let opponent = other.player.map { self.opponent($0, in: match) }
        let mine = match.currentParticipant?.player?.gamePlayerID == me.id
        matches[match.matchID] = match.status != .ended && (mine || local.status == .invited) ? match : nil
        return TurnSnapshot(id: match.matchID, opponent: opponent,
                            mine: mine,
                            invited: local.status == .invited,
                            declined: local.status == .declined || other.status == .declined,
                            ended: match.status == .ended, limit: match.matchDataMaximumSize, data: data,
                            localSeat: seat)
    }

    func write(_ action: TurnWrite, data: Data, snapshot: TurnSnapshot) async throws {
        try authorize()
        guard let match = matches.removeValue(forKey: snapshot.id), data.count <= match.matchDataMaximumSize,
              let local = match.participants.first(where: { $0.player?.gamePlayerID == me.id }),
              let other = match.participants.first(where: { $0 !== local }) else { throw MatchError.unavailable }
        switch action {
        case .save:
            try await match.saveCurrentTurn(withMatch: data)
        case .pass:
            try await match.endTurn(withNextParticipants: [other], turnTimeout: GKTurnTimeoutNone, match: data)
        case .decline where local.status == .invited:
            try await match.declineInvite()
        case .decline, .end(nil):
            local.matchOutcome = .quit
            other.matchOutcome = .quit
            try await match.endMatchInTurn(withMatch: data)
        case .end(let outcome?):
            local.matchOutcome = outcome == .win ? .won : outcome == .loss ? .lost : .tied
            other.matchOutcome = outcome == .win ? .lost : outcome == .loss ? .won : .tied
            try await match.endMatchInTurn(withMatch: data)
        }
    }
}
