import SwiftUI

struct ArenaRule: View {
    var body: some View { Rectangle().fill(Ink.edge.opacity(0.48)).frame(height: 1) }
}

struct BookmarkButton: View {
    @Environment(Arena.self) private var arena
    let record: MatchRecord
    @State private var marked: Bool?

    var body: some View {
        let value = marked ?? record.bookmark
        Button {
            do {
                guard let store = arena.store else { throw MatchError.unavailable }
                let new = try store.toggleBookmark(record.id)
                marked = new.bookmark
                arena.feedback(.select)
                try arena.applyUpdate(new)
            } catch { arena.report(error) }
        } label: {
            Image(systemName: value ? "bookmark.fill" : "bookmark")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(value ? Ink.lime : Ink.secondary)
                .frame(width: 42, height: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("bookmark")
        .accessibilityLabel(value ? "Remove bookmark" : "Bookmark match")
        .accessibilityAddTraits(value ? .isSelected : [])
        .onChange(of: record.bookmark) { marked = record.bookmark }
    }
}

struct HistoryView: View {
    @Environment(Arena.self) private var arena
    @Binding var filter: MatchFilter
    var friend: Player?
    @State private var showFilter = false
    @State private var retry = 0

    private struct Request: Equatable {
        let filter: MatchFilter
        let revision: Int?
        let retry: Int
    }

    var body: some View {
        let store = arena.store
        let pages = friend == nil ? store?.history : store?.sharedHistory
        let query = friend.map { MatchFilter(bookmarked: filter.bookmarked, opponentID: $0.id) } ?? filter
        let request = Request(filter: query, revision: store?.resultsRevision, retry: retry)
        let result = pages?.result(for: query)
        let retryPage = result?.failed == true && result?.revision == request.revision
        let empty = store?.historyIsEmpty == true
        let records = empty ? [] : result?.value?.records ?? []
        LazyVStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(friend == nil ? "Game history" : "Shared history").font(.arenaBold(21))
                Spacer()
                Button { filter.bookmarked.toggle() } label: {
                    Image(systemName: filter.bookmarked ? "bookmark.fill" : "bookmark")
                        .frame(width: 42, height: 44)
                }
                .accessibilityLabel("Bookmarked games")
                .accessibilityAddTraits(filter.bookmarked ? .isSelected : [])
                if friend == nil {
                    Button { showFilter = true } label: {
                        Image(systemName: filter == MatchFilter() ? "line.3.horizontal.decrease.circle" :
                                "line.3.horizontal.decrease.circle.fill").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("History filters")
                }
            }
            .font(.system(size: 21, weight: .semibold)).foregroundStyle(Ink.mint)
            if filter != MatchFilter() {
                Button("Clear filters") { filter = MatchFilter() }
                    .font(.arenaBold(15)).frame(minHeight: 38)
            }
            ForEach(records) { record in
                MatchRow(record: record, showBookmark: true)
            }
            if !empty, store == nil || result?.needsRetry == true || retryPage {
                Button("Retry loading history") { retry += 1 }.padding(.vertical)
            } else if !empty, result?.value == nil {
                CareerProgress().frame(maxWidth: .infinity).padding()
            } else if !empty, let store, result?.revision == store.resultsRevision,
                      let offset = result?.value?.nextOffset {
                CareerProgress().frame(maxWidth: .infinity).padding()
                    .task(id: offset) { await pages?.load(from: store, filter: query, next: true) }
            } else if records.isEmpty {
                if filter != MatchFilter() {
                    EmptyMessage(symbol: "magnifyingglass", title: "No matching games",
                                 detail: "Change the filters to see more of your history.")
                } else {
                    EmptyMessage(symbol: "clock", title: "No games yet", detail: "Finish a round to see it here.")
                }
            }
        }
        .task(id: request) {
            guard let store else { arena.launch(); return }
            await pages?.load(from: store, filter: query, next: retryPage)
        }
        .sheet(isPresented: $showFilter) { FilterSheet(filter: $filter, performance: false) }
    }
}

struct FilterChoice<T: Hashable>: View {
    let title: String
    let choices: [T]
    @Binding var value: T?
    let label: (T) -> String

    var body: some View {
        HStack {
            Text(title).font(.arena(16))
            Spacer(minLength: 8)
            Menu {
                Picker(title, selection: $value) {
                    Text("All").tag(nil as T?)
                    ForEach(choices, id: \.self) { item in Text(label(item)).tag(Optional(item)) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(value.map(label) ?? "All").lineLimit(1).minimumScaleFactor(0.75)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 13, weight: .bold))
                }
                .font(.arenaBold(16)).foregroundStyle(value == nil ? Ink.secondary : Ink.lime)
                .frame(minHeight: 44)
            }
            .accessibilityLabel(title)
        }
    }
}

struct FilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Arena.self) private var arena
    @Binding var filter: MatchFilter
    let performance: Bool
    @State private var start = Calendar.current.date(byAdding: .day, value: -29, to: .now) ?? .now
    @State private var end = Date.now
    @State private var customDates = false
    private let inset: CGFloat = 22

    var body: some View {
        let options = arena.store?.options
        let players = options?.value?.players ?? [:]
        let durations = (options?.value?.durations ?? []).union([0, 30, 60, 90, 120]).sorted()
        let qualities = Quality.presets + (options?.value?.hasLegacyQuality == true ? Quality.legacy : [])
        VStack(spacing: 14) {
            HStack {
                Text("Filters").font(.arenaBold(26))
                Spacer()
                Button("Reset") { filter = MatchFilter(); customDates = false }
                    .font(.arenaBold(16)).foregroundStyle(Ink.mint)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("resetFilters")
            }
            .padding(.horizontal, inset)
            ScrollView {
                VStack(spacing: 8) {
                    if options?.needsRetry == true {
                        Button("Retry loading filters") { Task { await arena.store?.refreshOptions() } }
                    }
                    if performance {
                        FilterChoice(title: "Players", choices: MatchFilter.Kind.allCases, value: $filter.kind) { $0.rawValue }
                        FilterChoice(title: "Play style", choices: MatchFilter.Delivery.allCases, value: $filter.delivery) { $0.rawValue }
                        FilterChoice(title: "Selected minimum", choices: qualities, value: $filter.minimum) { $0.presetLabel }
                    } else {
                        HStack {
                            Image(systemName: "magnifyingglass")
                            TextField("Search opponent or mode", text: $filter.search)
                                .autocorrectionDisabled()
                                .submitLabel(.search)
                            if !filter.search.isEmpty {
                                Button { filter.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                                    .accessibilityLabel("Clear search")
                            }
                        }
                        .font(.arena(16)).padding(12).background(Ink.deep, in: .rect(cornerRadius: 14))
                        filterToggle("Bookmarks only", isOn: $filter.bookmarked)
                        FilterChoice(title: "Mode", choices: GameMode.allCases, value: $filter.mode) { $0.title }
                        FilterChoice(title: "Opponent", choices: players.keys.sorted { (players[$0] ?? "") < (players[$1] ?? "") },
                                     value: $filter.opponentID) { players[$0] ?? "Player" }
                        FilterChoice(title: "Outcome", choices: MatchFilter.Result.allCases, value: $filter.outcome) { $0.rawValue }
                    }
                    ArenaRule()
                    FilterChoice(title: "Board size", choices: Array(GameConfig.sizes), value: $filter.size) { "\($0) letters" }
                    FilterChoice(title: "Duration", choices: durations, value: $filter.seconds) { $0 == 0 ? "Untimed" : "\($0)s" }
                    FilterChoice(title: "Actual quality", choices: qualities, value: $filter.quality) { $0.gradeLabel }
                    if performance {
                        ArenaRule()
                        filterToggle("Date range", isOn: $customDates)
                        if customDates {
                            DatePicker("From", selection: $start, in: ...min(end, Date.now), displayedComponents: .date)
                            DatePicker("Through", selection: $end, in: start...max(start, Date.now), displayedComponents: .date)
                        }
                    }
                }
                .padding(.horizontal, inset)
            }
            .scrollDismissesKeyboard(.immediately)
            Button("Done") { dismiss() }.buttonStyle(KeyStyle(height: 56))
                .padding(.horizontal, inset)
        }
        .padding(.vertical, inset)
        .foregroundStyle(Ink.ivory)
        .presentationBackground(Ink.surface)
        .onChange(of: customDates) { applyDates() }
        .onChange(of: start) { applyDates() }
        .onChange(of: end) { applyDates() }
        .onAppear {
            if let interval = filter.interval {
                start = interval.start
                end = interval.end.addingTimeInterval(-1)
                customDates = true
            }
        }
        .task(id: arena.store?.resultsRevision) { await arena.store?.refreshOptions() }
    }

    private func filterToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .font(.arena(16))
            .frame(minHeight: 44)
            .padding(.trailing, 2)
    }

    private func applyDates() {
        let calendar = Calendar.current
        if customDates, let upper = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)) {
            filter.interval = DateInterval(start: calendar.startOfDay(for: start), end: upper)
        } else {
            filter.interval = nil
        }
    }
}
