import SwiftUI

struct FriendsView: View {
    @Environment(Arena.self) private var arena
    @State private var query = ""
    @State private var selected: Player?
    @State private var linked: Player?
    @State private var results: [Player] = []
    @State private var share: URL?
    @State private var busy = false
    @State private var searching = false
    @State private var note: String?
    private var center: ArenaAccount { arena.center }
    private var contacts: Contacts { center.contacts }
    private var prefix: String { query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                PageHeading(title: "Friends")
                if center.available {
                    search
                    if let note { Text(note).font(.arena(15)).foregroundStyle(Ink.coral) }
                    if let linked {
                        heading("Friend link")
                        row(linked)
                        Button("Dismiss") { self.linked = nil }.font(.arena(15))
                    }
                    if prefix.isEmpty {
                        links
                        directory
                    } else {
                        matches
                    }
                } else {
                    AccountAccess()
                }
            }
            .padding(20).frame(maxWidth: 520)
        }
        .background { ArenaBackdrop() }
        .scrollDismissesKeyboard(.immediately)
        .refreshable { await center.loadFriends() }
        .task(id: center.player?.id) { await center.loadFriends() }
        .task(id: prefix) { await searchPlayers() }
        .task(id: center.available ? arena.pendingFriendLink : nil) {
            guard let api = center.api, center.available, let token = arena.pendingFriendLink else { return }
            do {
                let player: Player = try await api.call("friend-link/\(token)")
                guard !Task.isCancelled, api.token == center.session?.token else { return }
                linked = player
                arena.pendingFriendLink = nil
            } catch { if !Task.isCancelled { note = error.localizedDescription } }
        }
        .confirmationDialog(selected?.name ?? "Challenge", isPresented: Binding(
            get: { selected != nil }, set: { if !$0 { selected = nil } }), titleVisibility: .visible, presenting: selected
        ) { friend in
            Button("Asynchronous challenge") { arena.screen = .setup(Setup(mode: .friend, opponent: friend)) }
            Button("Live match") { arena.screen = .setup(Setup(mode: .live, opponent: friend)) }
        }
    }

    private var search: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(Ink.secondary)
            TextField("Search by username", text: $query)
                .autocorrectionDisabled().textInputAutocapitalization(.never).font(.arena(17))
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("Clear search")
            }
        }
        .padding(14).background(Ink.deep.opacity(0.65), in: .rect(cornerRadius: 14))
    }

    private var links: some View {
        HStack {
            if let share {
                ShareLink(item: share, message: Text("Find me on Anagram Arena: @\(arena.me.name)")) {
                    Label("Share my friend link", systemImage: "square.and.arrow.up")
                }
            } else {
                Button {
                    perform { share = try await center.shareLink() }
                } label: {
                    Label("Create friend link", systemImage: "link")
                }
            }
            Spacer()
            Menu {
                Button("Revoke friend link", role: .destructive) {
                    perform { try await center.change("friend-link", method: "DELETE"); share = nil }
                }
            } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
            .accessibilityLabel("Manage link")
        }
        .disabled(busy)
        .foregroundStyle(Ink.mint).font(.arenaBold(17))
    }

    @ViewBuilder private var directory: some View {
        switch center.friends {
        case .unloaded:
            ProgressView("Finding friends").padding()
        case .failed(let message):
            EmptyMessage(symbol: "person.2.slash", title: "Friends unavailable", detail: message)
            Button("Try again") { Task { await center.loadFriends() } }.font(.arenaBold(18))
        case .loaded(let friends):
            group("Requests", contacts.received)
            group("Your friends", friends)
            group("Sent requests", contacts.sent)
            if friends.isEmpty && contacts.received.isEmpty && contacts.sent.isEmpty {
                EmptyMessage(symbol: "person.2", title: "Find your first opponent",
                             detail: "Search for a username or share your friend link to play together.")
            }
            if !contacts.blocked.isEmpty {
                DisclosureGroup("Blocked players") {
                    ForEach(contacts.blocked) { row($0) }
                }.font(.arenaBold(16))
            }
        }
    }

    @ViewBuilder private var matches: some View {
        if searching {
            ProgressView("Searching").padding()
        } else if prefix.count < 2 {
            Text("Type at least two characters.").font(.arena(16)).foregroundStyle(Ink.secondary)
        } else if results.isEmpty && note == nil {
            EmptyMessage(symbol: "magnifyingglass", title: "No matches", detail: "Try another username.")
        } else {
            ForEach(results) { row($0) }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.arenaBold(21)).padding(.top, 4)
    }

    @ViewBuilder private func group(_ title: String, _ list: [Player]) -> some View {
        if !list.isEmpty {
            heading(title)
            ForEach(list) { row($0) }
        }
    }

    private func row(_ player: Player) -> some View {
        let friend = contacts.friends.contains { $0.id == player.id }
        let received = contacts.received.contains { $0.id == player.id }
        let sent = contacts.sent.contains { $0.id == player.id }
        let blocked = contacts.blocked.contains { $0.id == player.id }
        return HStack(spacing: 8) {
            Button { arena.friendProfile = player } label: {
                HStack(spacing: 10) {
                    Avatar(player: player, size: 36)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(player.name).font(.arenaBold(17)).lineLimit(1).minimumScaleFactor(0.7)
                        if friend { Text("Head-to-head").font(.arena(14)).foregroundStyle(Ink.secondary) }
                    }
                    Spacer(minLength: 0)
                }.contentShape(.rect)
            }.buttonStyle(.plain).disabled(!friend)
            if blocked {
                Button("Unblock") { act("blocks/\(player.id)", "DELETE") }
            } else {
                if friend {
                    Button("Challenge") { selected = player }
                } else if received {
                    Button("Accept") { act("friends/\(player.id)/accept", "POST") }
                } else if sent {
                    Button("Cancel") { act("friends/\(player.id)", "DELETE") }
                } else {
                    Button("Add friend") { act("friends/\(player.id)", "POST") }
                }
                Menu {
                    if friend || received {
                        Button(friend ? "Remove friend" : "Decline request", role: .destructive) {
                            act("friends/\(player.id)", "DELETE")
                        }
                    }
                    Button("Block player", role: .destructive) { act("blocks/\(player.id)", "PUT") }
                } label: { Image(systemName: "ellipsis").frame(width: 32, height: 44) }
                .accessibilityLabel("More actions for \(player.name)")
            }
        }
        .font(.arenaBold(16)).tint(Ink.mint).disabled(busy)
        .padding(.bottom, 10).overlay(alignment: .bottom) { ArenaRule() }
    }

    private func act(_ path: String, _ method: String) {
        perform {
            try await center.change(path, method: method)
            if path.hasPrefix("blocks/") { query = ""; linked = nil }
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        note = nil
        Task {
            defer { busy = false }
            do { try await operation() }
            catch { note = error.localizedDescription }
        }
    }

    private func searchPlayers() async {
        let text = prefix
        results = []
        note = nil
        searching = false
        guard text.count >= 2, let api = center.api else { return }
        searching = true
        defer { if !Task.isCancelled { searching = false } }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let found: [Player] = try await api.call("players", query: [URLQueryItem(name: "q", value: text)])
            if !Task.isCancelled && text == prefix { results = found }
        } catch { if !Task.isCancelled { note = error.localizedDescription } }
    }
}
