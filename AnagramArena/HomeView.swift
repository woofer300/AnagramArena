import SwiftUI

struct Wordmark: View {
    let width: CGFloat
    var body: some View {
        Image(.wordmark)
            .resizable().scaledToFit()
            .frame(width: width)
            .shadow(color: .black.opacity(0.25), radius: 1, y: 4)
            .accessibilityLabel("Anagram Arena")
            .background { TrackLines().frame(width: width * 1.4, height: width) }
    }
}

struct PageHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.arenaBold(32))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

struct EmptyMessage: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 30, weight: .semibold)).foregroundStyle(Ink.mint)
            Text(title).font(.arenaBold(20))
            Text(detail).font(.arena(16)).foregroundStyle(Ink.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 36)
        .frame(maxWidth: .infinity)
    }
}

struct HomeView: View {
    @Environment(Arena.self) private var arena
    @State private var settings = false

    var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width, 500)
            let compact = geometry.size.height < 680
            ScrollView {
                VStack(spacing: compact ? 16 : 24) {
                    HStack {
                        if let player = arena.center.player {
                            Button { arena.center.profile() } label: {
                                HStack {
                                    Avatar(player: player, size: 32)
                                    Text(player.name).font(.arenaBold(16)).lineLimit(1)
                                }
                            }.buttonStyle(.plain)
                        }
                        Spacer()
                        IconKey(symbol: "gearshape.fill", label: "Settings") { settings = true }
                    }
                    Wordmark(width: width * (compact ? 0.58 : 0.68))
                        .padding(.bottom, compact ? 8 : 18)
                    VStack(spacing: 12) {
                        Button { arena.screen = .online } label: {
                            Label("Play Online", systemImage: "globe")
                        }
                        .buttonStyle(KeyStyle(height: compact ? 60 : 68))
                        .disabled(arena.finding)
                        Button { arena.friendProfile = nil; arena.tab = .friends } label: {
                            Label("Challenge Friend", systemImage: "person.2.fill")
                        }
                        .buttonStyle(KeyStyle(tone: .ivory, height: 58))
                        Button {
                            arena.screen = .setup(Setup(mode: .solo, config: arena.preferences.solo))
                        } label: {
                            Label("Solo Practice", systemImage: "person.fill")
                        }
                        .buttonStyle(KeyStyle(tone: .dark, height: 58))
                        .accessibilityIdentifier("solo")
                    }
                    if arena.finding { ProgressView("Connecting to Game Center") }
                    if let note = arena.networkNote ?? arena.matchNotes.values.first {
                        Button { Task { await arena.sync() } } label: {
                            Label(arena.networkNote == nil ? note : "Sync paused. Tap to retry.", systemImage: "arrow.clockwise")
                                .font(.arena(15)).foregroundStyle(Ink.secondary)
                        }
                        .accessibilityHint("Retry sync")
                    }
                    active("Ready to Play") { $0.phase == .ready && $0.plan.mode == .friend }
                    active("Your Turn") { $0.phase == .ready && $0.plan.mode == .quick }
                    active("Invitations") { [.invited, .sending, .declining].contains($0.phase) }
                    active("Pending Submissions") { $0.phase == .submitting && $0.plan.mode == .friend }
                    active("Waiting for Opponent") { $0.phase == .waiting || ($0.phase == .submitting && $0.plan.mode == .quick) }
                    active("On Another Device") { $0.phase == .claimedElsewhere }
                    if let store = arena.store, store.activeRows.needsRetry || store.recentRows.needsRetry {
                        Button("Retry loading games") { arena.reloadRows() }.font(.arena(15))
                    }
                    if let recent = arena.store?.recentRows.value, !recent.isEmpty {
                        VStack(spacing: 2) {
                            HStack {
                                Text("Recent games").font(.arenaBold(22))
                                Spacer()
                                Button("See all") {
                                    arena.historyFilter = MatchFilter()
                                    arena.careerPage = .history
                                    arena.tab = .career
                                }.font(.arenaBold(16)).foregroundStyle(Ink.mint)
                            }
                            .frame(minHeight: 40)
                            ForEach(recent) { record in MatchRow(record: record) }
                        }
                    }
                }
                .padding(.horizontal, width * 0.055)
                .padding(.top, 10)
                .padding(.bottom, 32)
                .frame(width: width)
                .frame(maxWidth: .infinity)
            }
            .refreshable {
                arena.reloadRows()
                arena.cloud.request(arena)
                await arena.sync()
            }
        }
        .background { ArenaBackdrop() }
        .sheet(isPresented: $settings) { SettingsView() }
    }

    @ViewBuilder private func active(_ title: String, including: (MatchRecord) -> Bool) -> some View {
        let records = arena.activeMatches.filter(including)
        if !records.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.arenaBold(22))
                ForEach(records) { record in MatchRow(record: record) }
            }
        }
    }
}

struct MatchRow: View {
    @Environment(Arena.self) private var arena
    let record: MatchRecord
    var showBookmark = false

    var body: some View {
        let plan = record.plan
        HStack(spacing: 2) {
            Button { arena.open(record) } label: {
                HStack(spacing: 10) {
                    Avatar(player: plan.mode == .solo ? record.me : record.opponent, size: 38)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(record.opponent?.name ?? plan.mode.title).font(.arenaBold(17)).lineLimit(1)
                            Spacer(minLength: 4)
                            if let local = record.local {
                                Text(local.score.formatted()).font(.numerals(18)).foregroundStyle(Ink.lime)
                                if let rival = record.rival {
                                    Text(rival.score.formatted()).font(.numerals(18)).foregroundStyle(Ink.mint)
                                }
                            }
                        }
                        Text("\(plan.config.size) letters \u{00b7} \(plan.config.duration) \u{00b7} \(plan.preview) \u{00b7} \(modeLabel)")
                            .font(.arena(14)).foregroundStyle(Ink.secondary)
                        HStack {
                            let date = Date.FormatStyle.dateTime.year().month(.abbreviated).day().hour().minute()
                            Text(record.date, format: record.archived ? date : date.second())
                            Spacer(minLength: 4)
                            Text(record.status).font(.arenaBold(13))
                                .foregroundStyle(record.outcome == .loss ? Ink.coral : Ink.mint)
                        }.font(.arena(12)).foregroundStyle(Ink.secondary)
                    }
                    .lineLimit(1).minimumScaleFactor(0.78)
                }
                .padding(.vertical, 12).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("matchRow")
            if showBookmark { BookmarkButton(record: record) }
        }
        .overlay(alignment: .bottom) { ArenaRule() }
    }

    private var modeLabel: String {
        switch record.plan.mode {
        case .solo: record.plan.quality.title
        case .quick: "Public"
        case .friend: "Friend"
        case .live: "Live"
        }
    }
}

struct SettingsView: View {
    @Environment(Arena.self) private var arena
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var preferences = arena.preferences
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    PageHeading(title: "Settings")
                    IconKey(symbol: "xmark", label: "Done") { dismiss() }
                }
                Toggle(isOn: $preferences.sound) { Label("Sound effects", systemImage: "speaker.wave.2.fill") }
                Toggle(isOn: $preferences.haptics) { Label("Haptics", systemImage: "iphone.radiowaves.left.and.right") }
                Button {
                    dismiss()
                    arena.screen = .tutorial(welcome: false)
                } label: {
                    HStack {
                        Label("How to Play", systemImage: "questionmark.circle")
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 14, weight: .bold))
                    }
                    .foregroundStyle(Ink.mint)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("howToPlay")
                Divider()
                if let player = arena.center.player {
                    Button {
                        arena.center.profile()
                    } label: {
                        HStack {
                            Avatar(player: player)
                            Text(player.name)
                            Spacer()
                            Text("Game Center").foregroundStyle(Ink.mint).font(.arena(15))
                        }
                    }
                } else {
                    Button("Game Center sign-in") { dismiss(); arena.tab = .friends }
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("iCloud", systemImage: "icloud")
                        Spacer()
                        Text(arena.cloud.status.label).font(.arena(15)).foregroundStyle(Ink.secondary)
                        if arena.cloud.status == .checking {
                            ProgressView().frame(width: 44, height: 44)
                        } else {
                            IconKey(symbol: "arrow.clockwise", label: "Sync now") { arena.cloud.request(arena) }
                        }
                    }
                    Text(arena.cloud.explanation ?? (arena.cloud.status == .local
                         ? "Games are saved here. Sign in to iCloud in Settings to sync this profile."
                         : "History, bookmarks and preferences sync privately for this profile."))
                        .font(.arena(15)).foregroundStyle(Ink.secondary)
                }
                Divider()
                Button("Restore default solo settings") { preferences.solo = .standard }
                    .foregroundStyle(Ink.mint).disabled(preferences.solo == .standard)
                Text(GameConfig.standard.summary).font(.arena(15)).foregroundStyle(Ink.secondary)
                Divider()
                let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
                Text("Anagram Arena \(version)").foregroundStyle(Ink.secondary).font(.arena(15))
            }
            .font(.arenaBold(18))
            .padding(24)
        }
        .foregroundStyle(Ink.ivory)
        .presentationBackground(Ink.surface)
        .sensoryFeedback(.selection, trigger: preferences.haptics) { _, value in value }
    }
}
