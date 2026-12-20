import SwiftUI

struct Avatar: View {
    @Environment(Arena.self) private var arena
    let player: Player?
    var size: CGFloat = 44
    @State private var photo: (id: String, image: UIImage)?

    var body: some View {
        ZStack {
            Circle().fill(Ink.surface)
            if let player, let image = photo?.id == player.id ? photo?.image : arena.center.cachedPhoto(for: player.id) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: player == nil ? "person.badge.clock.fill" : "person.fill")
                    .font(.system(size: size * 0.44)).foregroundStyle(Ink.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
        .task(id: player.map { "\($0.id)-\(arena.center.players[$0.id] != nil)" }) {
            if let player, let image = await arena.center.photo(for: player.id), !Task.isCancelled {
                photo = (player.id, image)
            }
        }
    }
}

struct AccountAccess: View {
    @Environment(Arena.self) private var arena

    var body: some View {
        let center = arena.center
        VStack(spacing: 8) {
            if center.restricted {
                EmptyMessage(symbol: "lock", title: "Multiplayer restricted",
                             detail: "This Game Center account can play solo but can\u{2019}t join online games.")
            } else {
                EmptyMessage(symbol: "person.crop.circle", title: "Connect to Game Center",
                             detail: "Play against friends and online opponents. Solo Practice is always available without signing in.")
                Button("Sign in to Game Center") { center.signIn() }
                    .buttonStyle(KeyStyle(height: 56))
                if let note = center.authNote {
                    Text(note).font(.arena(15)).multilineTextAlignment(.center)
                        .foregroundStyle(Ink.secondary).padding(.top)
                }
            }
        }
    }
}

struct FriendsView: View {
    @Environment(Arena.self) private var arena
    @State private var query = ""
    @State private var selected: Player?

    var body: some View {
        let center = arena.center
        ScrollView {
            LazyVStack(spacing: 16) {
                HStack {
                    PageHeading(title: "Friends")
                    if center.player != nil {
                        IconKey(symbol: "person.badge.plus", label: "Manage friends") { center.manageFriends() }
                    }
                }
                if center.available {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(Ink.secondary)
                        TextField("Search friends", text: $query)
                            .autocorrectionDisabled()
                            .font(.arena(17))
                    }
                    .padding(14).background(Ink.deep.opacity(0.65), in: .rect(cornerRadius: 14))
                    switch center.friends {
                    case .unloaded:
                        ProgressView("Finding friends").padding()
                    case .failed(let note):
                        EmptyMessage(symbol: "person.2.slash", title: "Friends unavailable", detail: note)
                        Button("Try again") { Task { await center.loadFriends() } }.font(.arenaBold(18))
                    case .loaded(let friends):
                        friendRows(friends)
                    }
                } else {
                    AccountAccess()
                }
            }
            .padding(20).frame(maxWidth: 520)
        }
        .background { ArenaBackdrop() }
        .scrollDismissesKeyboard(.immediately)
        .refreshable { await arena.center.loadFriends() }
        .task(id: center.available ? center.player?.id : nil) { await center.loadFriends() }
        .confirmationDialog(selected?.name ?? "Challenge", isPresented: Binding(
            get: { selected != nil }, set: { if !$0 { selected = nil } }), titleVisibility: .visible, presenting: selected
        ) { friend in
            Button("Asynchronous challenge") { arena.screen = .setup(Setup(mode: .friend, opponent: friend)) }
            Button("Live match") { arena.screen = .setup(Setup(mode: .live, opponent: friend)) }
        }
    }

    @ViewBuilder private func friendRows(_ friends: [Player]) -> some View {
        let list = friends.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        if list.isEmpty {
            EmptyMessage(symbol: "person.2", title: query.isEmpty ? "No friends available" : "No matches",
                         detail: query.isEmpty ? "Add Game Center friends who also share their friends list with Anagram Arena." : "Try another nickname.")
        }
        ForEach(list) { player in
            HStack {
                Button { arena.friendProfile = player } label: {
                    HStack(spacing: 12) {
                        Avatar(player: player)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(player.name).font(.arenaBold(18)).lineLimit(1)
                            Text("Head-to-head").font(.arena(14)).foregroundStyle(Ink.secondary)
                        }
                        Spacer()
                    }.contentShape(.rect)
                }.buttonStyle(.plain)
                Button("Challenge") { selected = player }.foregroundStyle(Ink.mint).font(.arenaBold(16))
            }
            .padding(.vertical, 4)
            .padding(.bottom, 10)
            .overlay(alignment: .bottom) { ArenaRule() }
        }
    }
}

struct LiveLobby: View {
    @Environment(Arena.self) private var arena
    let room: LiveRoom

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            ArenaCaption(text: "Live match")
            Avatar(player: room.friend, size: 74)
            Text(room.friend.name).font(.arenaBold(26)).lineLimit(2).minimumScaleFactor(0.8)
            if let plan = room.plan {
                Text("\(plan.config.size) letters  \u{00b7}  \(plan.config.duration)  \u{00b7}  \(plan.preview)")
                    .font(.arenaBold(18)).foregroundStyle(Ink.lime)
            }
            Spacer()
            switch room.phase {
            case .connecting: ProgressView("Connecting to Game Center")
            case .checking: ProgressView("Checking the board")
            case .ready:
                if room.ready {
                    ProgressView("Waiting for your friend")
                } else {
                    Text(room.remoteReady ? "Your friend is ready." : "The countdown starts when you\u{2019}re both ready.")
                        .font(.arena(17)).foregroundStyle(Ink.secondary)
                    Button("I\u{2019}m ready") { room.confirmReady() }.buttonStyle(KeyStyle())
                }
            case .syncing: ProgressView("Synchronizing clocks")
            case .countdown, .playing, .exchanging:
                Text(room.remaining > 0 ? "\(room.remaining)" : "Get set")
                    .font(.numerals(room.remaining > 0 ? 108 : 38, weight: .heavy))
                    .foregroundStyle(Ink.lime)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.easeOut(duration: 0.15), value: room.remaining)
                    .background { TrackLines().frame(width: 400, height: 180) }
            case .closed:
                Text(room.issue ?? "This invitation has ended.").font(.arena(18))
            }
            Spacer()
            Button(room.phase == .closed ? "Back" : "Cancel") {
                room.cancel()
                arena.home()
            }
            .buttonStyle(KeyStyle(tone: .dark, height: 54))
        }
        .multilineTextAlignment(.center).padding(22).frame(maxWidth: 500)
    }
}

struct OnlineView: View {
    @Environment(Arena.self) private var arena
    @State private var prepared: (Board, Double)?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                IconKey(symbol: "chevron.left", label: "Back", action: arena.home)
                Spacer()
            }
            Spacer()
            if !arena.center.available {
                AccountAccess()
            } else {
                Image(systemName: "globe").font(.system(size: 46)).foregroundStyle(Ink.lime)
                Text("Play Online").font(.arenaBold(30))
                Text(GameConfig.standard.summary)
                    .font(.arenaBold(17)).foregroundStyle(Ink.mint)
                Text("Play one round on the same board as another player. You don\u{2019}t need to be online together.")
                    .font(.arena(18))
                Text("You\u{2019}ll see the board maximum before you start. Once you join, the match stays in Your Turn until you play.")
                    .font(.arena(16)).foregroundStyle(Ink.secondary)
                if let error {
                    Text(error).foregroundStyle(Ink.coral)
                    Button("Try again") { retry += 1 }
                } else if let prepared {
                    Button("Join match") {
                        arena.confirm(Setup(mode: .quick), config: .standard, board: prepared.0, percentile: prepared.1)
                    }
                    .buttonStyle(KeyStyle()).padding(.top, 16)
                    Button("Cancel", action: arena.home).font(.arenaBold(17)).frame(height: 44)
                } else {
                    ProgressView("Preparing match")
                }
            }
            Spacer()
        }
        .multilineTextAlignment(.center)
        .padding(20).frame(maxWidth: 500)
        .task(id: retry) {
            error = nil
            do { prepared = try await BoardLibrary.shared.prepare(.standard) }
            catch { self.error = error.localizedDescription }
        }
    }
}

extension MatchRecord {
    var status: String {
        switch phase {
        case .sending: "Sending"
        case .ready: plan.mode == .friend ? "Ready" : "Your turn"
        case .claimedElsewhere: "In progress"
        case .invited: "Invitation"
        case .playing: "Playing"
        case .submitting: challenge == nil ? "Sending result" : "Saved here"
        case .waiting: challenge != nil ? "Sent" : opponent == nil ? "Matching" : "Waiting"
        case .completed: outcome?.rawValue ?? (hasForfeit ? "Forfeit" : "Finished")
        case .interrupted: "Unconfirmed"
        case .declining: "Declining"
        case .declined: "Declined"
        }
    }
}

struct TurnView: View {
    @Environment(Arena.self) private var arena
    let id: String
    @State private var busy = false

    var body: some View {
        let record = arena.activeMatches.first { $0.id == id }
        VStack(spacing: 0) {
            HStack {
                IconKey(symbol: "chevron.left", label: "Back", action: arena.home)
                Spacer()
            }
            ScrollView {
                preview(record)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(20).frame(maxWidth: 500)
    }

    private func preview(_ record: MatchRecord?) -> some View {
        VStack(spacing: 14) {
            if let record {
                let plan = record.plan
                ArenaCaption(text: plan.mode.title)
                Avatar(player: record.opponent, size: 86)
                Text(record.opponent?.name ?? (record.challenge == nil ? "Online opponent" : "Your friend"))
                    .font(.arenaBold(28)).minimumScaleFactor(0.75)
                Text("\(plan.config.size) letters  \u{00b7}  \(plan.config.duration)  \u{00b7}  \(plan.preview)")
                    .font(.arenaBold(19)).foregroundStyle(Ink.lime)
                Text("\(plan.config.minimum.preset)  \u{00b7}  \(plan.created.formatted(date: .abbreviated, time: .standard))")
                    .font(.arena(15)).foregroundStyle(Ink.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                VStack(spacing: 6) {
                    Text(message(record)).font(.arena(17))
                    if record.challenge != nil && (record.phase == .ready || record.phase == .invited) {
                        Text("One attempt. Leaving the app during play forfeits your round.")
                            .font(.arena(16)).foregroundStyle(Ink.secondary)
                    }
                }
                if let note = arena.matchNotes[id] ?? arena.networkNote {
                    Text(note).font(.arena(14)).foregroundStyle(Ink.coral)
                }
                if arena.turns == nil {
                    Text("Reconnect to Game Center to continue.").font(.arena(16)).foregroundStyle(Ink.mint)
                } else if busy {
                    ProgressView().frame(height: 56)
                } else {
                    actions(record)
                }
            } else {
                EmptyMessage(symbol: "clock", title: "Match closed", detail: "This challenge is no longer active.")
            }
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }

    private func message(_ record: MatchRecord) -> String {
        if record.phase == .sending { return "The challenge is saved. Reconnect to finish sending it." }
        if record.phase == .declining { return "Decline saved. Reconnect to finish sending it." }
        if record.challenge != nil {
            switch record.phase {
            case .invited: return "Accept now and play when you\u{2019}re ready. Both players need iCloud."
            case .ready:
                return record.hostID == record.me.id
                    ? "Invitation sent. You can play now."
                    : "Start any time. You each have your own timer."
            case .claimedElsewhere:
                return "Your round is reserved on another device. Open Anagram Arena there to finish or send it."
            default: return record.status
            }
        }
        if record.phase == .claimedElsewhere {
            return "This turn is reserved on another device. Open Anagram Arena there to finish or send your round."
        }
        if record.phase == .waiting { return "We\u{2019}ll let you know when it\u{2019}s your turn." }
        let state = record.opponentPlayed == true ? "Your opponent has played." : "Your opponent hasn\u{2019}t played yet."
        return state + " You get one attempt. Leaving the app during play forfeits your round."
    }

    @ViewBuilder private func actions(_ record: MatchRecord) -> some View {
        if record.phase == .invited {
            Button("Accept challenge") { respond(true) }.buttonStyle(KeyStyle())
        } else if record.phase == .ready {
            Button("Start round") {
                busy = true
                Task { await arena.playTurn(id); busy = false }
            }
            .buttonStyle(KeyStyle())
        } else {
            Button("Refresh match") {
                busy = true
                Task { await arena.sync(id); busy = false }
            }
            .buttonStyle(KeyStyle(tone: .dark))
        }
        if record.canDecline {
            Button("Decline challenge", role: .destructive) { respond(false) }.font(.arenaBold(17)).frame(height: 44)
        }
    }

    private func respond(_ accept: Bool) {
        guard let turns = arena.turns else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await turns.respond(id, accept: accept)
                guard turns.active, arena.turns === turns else { return }
                arena.matchNotes[id] = nil
                arena.reloadRows()
                if !accept, case .turn(let visible) = arena.screen, visible == id { arena.home() }
            } catch {
                guard turns.active else { return }
                await arena.sync(id)
                guard turns.active, let record = try? turns.store.summary(id) else { return }
                if record.phase != (accept ? .ready : .declined) { arena.report(error) }
            }
        }
    }
}
