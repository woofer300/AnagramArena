import SwiftUI

struct Avatar: View {
    let player: Player?
    var size: CGFloat = 44

    var body: some View {
        Circle().fill(Ink.surface)
            .overlay {
                Image(systemName: player == nil ? "person.badge.clock.fill" : "person.fill")
                    .font(.system(size: size * 0.44)).foregroundStyle(Ink.secondary)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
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
            case .connecting: ProgressView("Connecting to live game")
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
    @State private var prepared: (Board, Int)?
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
                        arena.confirm(Setup(mode: .quick), config: .standard, board: prepared.0, rank: prepared.1)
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
        case .ready: plan.mode.isFriend ? "Ready" : "Your turn"
        case .claimedElsewhere: "In progress"
        case .invited: "Invitation"
        case .playing: "Playing"
        case .submitting: plan.mode == .friend ? "Saved here" : "Sending result"
        case .waiting: plan.mode == .friend ? "Sent" : opponent == nil ? "Matching" : "Waiting"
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
                Text(record.opponent?.name ?? "Online opponent")
                    .font(.arenaBold(28)).minimumScaleFactor(0.75)
                Text("\(plan.config.size) letters  \u{00b7}  \(plan.config.duration)  \u{00b7}  \(plan.preview)")
                    .font(.arenaBold(19)).foregroundStyle(Ink.lime)
                Text("\(plan.config.pool.title)  \u{00b7}  \(plan.created.formatted(date: .abbreviated, time: .standard))")
                    .font(.arena(15)).foregroundStyle(Ink.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                VStack(spacing: 6) {
                    Text(message(record)).font(.arena(17))
                    if plan.mode == .friend && (record.phase == .ready || record.phase == .invited) {
                        Text("One attempt. The clock keeps running if you leave the app.")
                            .font(.arena(16)).foregroundStyle(Ink.secondary)
                    }
                }
                if let note = arena.matchNotes[id] ?? arena.networkNote {
                    Text(note).font(.arena(14)).foregroundStyle(Ink.coral)
                }
                if arena.turns == nil {
                    Text("Sign in to continue.").font(.arena(16)).foregroundStyle(Ink.mint)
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
        if record.plan.mode == .live && (record.phase == .ready || record.phase == .invited) {
            return "Join your friend in the live lobby. Both players must be ready before the countdown."
        }
        if record.plan.mode == .friend {
            switch record.phase {
            case .invited: return "Accept now and play when you\u{2019}re ready."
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
        if record.phase == .waiting { return "Waiting for your opponent to finish." }
        return "You get one attempt. The clock keeps running if you leave the app."
    }

    @ViewBuilder private func actions(_ record: MatchRecord) -> some View {
        if record.phase == .invited {
            Button("Accept challenge") { respond(true) }.buttonStyle(KeyStyle())
        } else if record.phase == .ready {
            Button(record.plan.mode == .live ? "Join lobby" : "Start round") {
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
