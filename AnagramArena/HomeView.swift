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
    @State private var guide = false
    @State private var recent: [MatchRecord] = []

    var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width, 500)
            let compact = geometry.size.height < 680
            ScrollView {
                VStack(spacing: compact ? 16 : 24) {
                    HStack {
                        IconKey(symbol: "questionmark", label: "How to play") { guide = true }
                        Spacer()
                        IconKey(symbol: "gearshape.fill", label: "Settings") { settings = true }
                    }
                    Wordmark(width: width * (compact ? 0.58 : 0.68))
                        .padding(.bottom, compact ? 8 : 18)
                    VStack(spacing: 12) {
                        Button {
                            arena.screen = .setup(Setup(mode: .solo, config: arena.preferences.solo))
                        } label: {
                            Label("Solo Practice", systemImage: "person.fill")
                        }
                        .buttonStyle(KeyStyle(tone: .dark, height: 58))
                        .accessibilityIdentifier("solo")
                    }
                    if !recent.isEmpty {
                        VStack(spacing: 2) {
                            HStack {
                                Text("Recent games").font(.arenaBold(22))
                                Spacer()
                                Button("See all") { arena.tab = .career }.font(.arenaBold(16)).foregroundStyle(Ink.mint)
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
        }
        .background { ArenaBackdrop() }
        .task(id: arena.store?.revision) {
            do { recent = try arena.store?.records(active: false, limit: 5).filter(\.canReview) ?? [] }
            catch { arena.report(error) }
        }
        .sheet(isPresented: $settings) { SettingsView() }
        .sheet(isPresented: $guide) { PlayGuide() }
    }
}

struct MatchRow: View {
    @Environment(Arena.self) private var arena
    let record: MatchRecord

    var body: some View {
        let plan = record.plan
        Button { Task { await arena.review(record) } } label: {
            HStack(spacing: 12) {
                Image(systemName: "person.fill")
                    .foregroundStyle(Ink.secondary)
                    .frame(width: 40, height: 40)
                    .background(Ink.surface, in: .circle)
                VStack(alignment: .leading, spacing: 4) {
                    Text(record.opponent?.name ?? plan.mode.title)
                        .font(.arenaBold(17)).lineLimit(1)
                    Text("\(plan.config.size) letters \u{00b7} \(plan.config.duration) \u{00b7} \(plan.preview)")
                        .font(.arena(14)).foregroundStyle(Ink.secondary)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 4) {
                    if let local = record.local {
                        Text(local.score.formatted()).font(.numerals(18)).foregroundStyle(Ink.lime)
                    }
                    Text(record.date, format: .dateTime.month(.abbreviated).day().hour().minute())
                        .font(.arena(12)).foregroundStyle(Ink.secondary).lineLimit(1)
                }
            }
            .padding(.vertical, 13)
            .contentShape(.rect)
            .overlay(alignment: .bottom) { Divider() }
        }
        .buttonStyle(.plain)
    }
}

struct CareerView: View {
    @Environment(Arena.self) private var arena
    @State private var history: [MatchRecord] = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                PageHeading(title: "Career")
                Text("History").font(.arenaBold(20)).foregroundStyle(Ink.mint)
                if history.isEmpty {
                    EmptyMessage(symbol: "clock", title: "No games yet", detail: "Finish a round to see it here.")
                }
                ForEach(history) { record in MatchRow(record: record) }
            }
            .padding(20).frame(maxWidth: 520)
        }
        .background { ArenaBackdrop() }
        .task(id: arena.store?.revision) {
            do { history = try arena.store?.records(active: false).filter(\.canReview) ?? [] }
            catch { arena.report(error) }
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
                Divider()
                Button("Restore default solo settings") { preferences.solo = .standard }
                    .foregroundStyle(Ink.mint).disabled(preferences.solo == .standard)
                Text("7 letters \u{00b7} 60 seconds \u{00b7} Exceptional+").font(.arena(15)).foregroundStyle(Ink.secondary)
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
