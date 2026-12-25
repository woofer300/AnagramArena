import AuthenticationServices
import SwiftUI

private struct AppleButton: View {
    @Environment(Arena.self) private var arena
    @State private var authorization = AppleAuthorization()
    var deleting = false

    var body: some View {
        SignInWithAppleButton(.signIn) { request in
            let next = AppleAuthorization()
            authorization = next
            next.prepare(request)
        } onCompletion: { result in
            Task { await arena.center.authorize(result, with: authorization, deleting: deleting) }
        }
        .signInWithAppleButtonStyle(.white)
        .frame(height: 54)
        .clipShape(.rect(cornerRadius: 15))
        .disabled(arena.center.working)
    }
}

struct AccountAccess: View {
    @Environment(Arena.self) private var arena
    @State private var username = ""

    var body: some View {
        let center = arena.center
        VStack(spacing: 14) {
            if center.session == nil {
                EmptyMessage(symbol: "person.crop.circle", title: "Play with friends",
                             detail: "Find friends by username and challenge them to a game. You can always play solo without signing in.")
                AppleButton()
            } else {
                EmptyMessage(symbol: "person.crop.circle.badge.plus", title: "Choose a username",
                             detail: "Friends can find you by this name. Use 3 to 20 letters, numbers or underscores.")
                TextField("Username", text: $username)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .font(.arenaBold(18)).padding(16)
                    .background(Ink.deep, in: .rect(cornerRadius: 14))
                Button("Continue") { Task { await center.choose(username) } }
                    .buttonStyle(KeyStyle(height: 56))
                    .disabled(center.working || username.range(of: "^[A-Za-z0-9_]{3,20}$", options: .regularExpression) == nil)
                Button("Sign out") { center.signOut() }.font(.arenaBold(16)).disabled(center.working)
            }
            if center.working { ProgressView() }
            if let note = center.authNote {
                Text(note).font(.arena(15)).multilineTextAlignment(.center).foregroundStyle(Ink.coral)
            }
        }
    }
}

struct AccountSettings: View {
    @Environment(Arena.self) private var arena
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false
    @State private var deleting = false

    var body: some View {
        let center = arena.center
        HStack {
            Avatar(player: center.player, size: 34)
            Text(center.player?.name ?? "Apple Account")
            Spacer()
            Button("Sign out") { dismiss(); center.signOut() }.foregroundStyle(Ink.mint)
        }
        if center.available {
            Button { Task { await arena.notifications?.register(ask: true, showSettings: true) } } label: {
                Label("Game notifications", systemImage: "bell.badge")
            }.foregroundStyle(Ink.mint)
        }
        if deleting {
            Text("Sign in again to permanently delete your account, friendships and synced history. This cannot be undone.")
                .font(.arena(16)).foregroundStyle(Ink.coral)
            AppleButton(deleting: true)
            if let note = center.authNote { Text(note).font(.arena(15)).foregroundStyle(Ink.coral) }
            Button("Cancel") { deleting = false }.disabled(center.working)
        } else {
            Button("Delete account", role: .destructive) { confirming = true }
                .font(.arena(15)).foregroundStyle(Ink.coral)
                .confirmationDialog("Delete your Anagram Arena account?", isPresented: $confirming, titleVisibility: .visible) {
                    Button("Continue to verification", role: .destructive) { deleting = true }
                }
        }
    }
}
