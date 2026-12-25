import UIKit
import UserNotifications

nonisolated struct PushRoute: Sendable {
    let owner: String
    let matchID: String?

    init?(_ payload: [AnyHashable: Any]) {
        guard let owner = payload["owner"] as? String, let kind = payload["kind"] as? String else { return nil }
        self.owner = owner
        if kind == "request" || kind == "accepted" { matchID = nil }
        else {
            guard let id = payload["matchID"] as? String, UUID(uuidString: id) != nil else { return nil }
            matchID = id
        }
    }
}

@MainActor
final class Notifications: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private weak var arena: Arena?
    private var token: String?
    private var pending: PushRoute?
    private var registered: (session: String, token: String)?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func attach(_ arena: Arena) {
        self.arena = arena
        if let pending { self.pending = nil; receive(pending, opened: true) }
    }

    func register(ask: Bool, showSettings: Bool = false) async {
        guard let arena, arena.center.available else { registered = nil; return }
        let center = UNUserNotificationCenter.current()
        do {
            var status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined && ask {
                _ = try await center.requestAuthorization(options: [.alert, .sound])
                status = await center.notificationSettings().authorizationStatus
            }
            if status == .authorized || status == .provisional {
                UIApplication.shared.registerForRemoteNotifications()
                await upload()
            }
            if showSettings, let settings = URL(string: UIApplication.openNotificationSettingsURLString) {
                await UIApplication.shared.open(settings)
            }
        } catch { if ask { arena.report(error) } }
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        token = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { await upload() }
    }

    private func upload() async {
        guard let token, let api = arena?.center.api, let session = api.token, arena?.center.available == true,
              registered?.session != session || registered?.token != token else { return }
        do {
            try await api.change("devices", method: "PUT", body: ["token": token])
            if session == arena?.center.session?.token { registered = (session, token) }
        } catch { registered = nil }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        if let route = PushRoute(notification.request.content.userInfo) { await receive(route, opened: false) }
        return []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        if let route = PushRoute(response.notification.request.content.userInfo) { await receive(route, opened: true) }
    }

    private func receive(_ route: PushRoute, opened: Bool) {
        guard let arena else { if opened { pending = route }; return }
        guard route.owner == arena.me.id, route.owner == arena.center.player?.id else { return }
        if let id = route.matchID {
            if opened {
                arena.pendingRoute = (route.owner, id)
                arena.routeNeedsRefresh = true
            }
            arena.submit(id)
        } else {
            Task {
                guard await arena.center.loadFriends(), opened, arena.me.id == route.owner,
                      arena.center.player?.id == route.owner else { return }
                arena.pendingFriends = true
                arena.routeIfPossible()
            }
        }
    }
}
