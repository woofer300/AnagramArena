import Charts
import SwiftUI

struct PerformanceView: View {
    let data: CareerData
    @Binding var filter: MatchFilter
    @State private var report: PerformanceReport?
    @State private var showFilters = false
    @State private var metric = TrendMetric.score

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button { showFilters = true } label: {
                        Label("Filters", systemImage: "line.3.horizontal.decrease.circle")
                            .font(.arenaBold(16)).foregroundStyle(Ink.mint)
                    }
                    Spacer()
                    Button("Default setup") { filter = .standard }.font(.arenaBold(15))
                    if filter != MatchFilter() {
                        Button("Reset") { filter = MatchFilter() }.font(.arena(15))
                    }
                }
                .frame(minHeight: 38)
                Text(filterDescription).font(.arena(14)).foregroundStyle(Ink.secondary)
                if let report {
                    Text("\(report.count.formatted()) qualifying \(report.count == 1 ? "game" : "games")")
                        .font(.arenaBold(18))
                }
            }
            if let report {
                if report.count == 0 {
                    EmptyMessage(symbol: "chart.xyaxis.line", title: "No qualifying games",
                                 detail: "Change your filters or play another round.")
                } else {
                    trend(report)
                    scoring(report)
                    efficiency(report)
                    distribution(report)
                    progression(report)
                }
            } else {
                ProgressView("Calculating").frame(maxWidth: .infinity).padding()
            }
        }
        .padding(.bottom, 32)
        .sheet(isPresented: $showFilters) { FilterSheet(filter: $filter, performance: true) }
        .task(id: filter) {
            let result = await Self.compute(data, filter: filter)
            if !Task.isCancelled { report = result }
        }
    }

    @concurrent
    private nonisolated static func compute(_ data: CareerData, filter: MatchFilter) async -> PerformanceReport {
        data.performance(filter: filter)
    }

    private var filterDescription: String {
        let settings = [filter.kind?.rawValue, filter.delivery?.rawValue, filter.size.map { "\($0) letters" },
                        filter.seconds.map { $0 > 0 ? "\($0)s" : "Untimed" }, filter.minimum?.preset,
                        filter.quality.map { "\($0.title) boards" }].compactMap { $0 }
        var text = settings.isEmpty ? "All settings" : settings.joined(separator: " \u{00b7} ")
        if let dates = filter.interval {
            let first = dates.start.formatted(date: .abbreviated, time: .omitted)
            let last = dates.end.addingTimeInterval(-1).formatted(date: .abbreviated, time: .omitted)
            text += "\n\(first) \u{2013} \(last)"
        } else {
            text += " \u{00b7} All dates"
        }
        return text
    }

    private func trend(_ report: PerformanceReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Metric", selection: $metric) {
                ForEach(TrendMetric.allCases, id: \.self) { metric in Text(metric.rawValue).tag(metric) }
            }
            .pickerStyle(.segmented)
            let samples = report.trends[metric] ?? []
            TrendChart(samples: samples, metric: metric).frame(height: 178)
            HStack(spacing: 12) {
                Label("Per game", systemImage: "circle.fill").foregroundStyle(Ink.mint)
                if report.count >= 10 {
                    Label("10-game average", systemImage: "minus").foregroundStyle(Ink.lime)
                }
            }
            .font(.arena(14))
            if filter.interval != nil {
                let delta = report.change(metric)
                let difference = metric == .completion ?
                    delta.map { "\(StatText.number($0 * 100, signed: true, places: 2)) pp" } ?? StatText.unavailable :
                    StatText.number(delta, signed: true)
                StatRow("vs. previous period", difference)
            } else {
                Button("Select dates to compare periods") { showFilters = true }
                    .font(.arena(14)).foregroundStyle(Ink.secondary)
            }
        }
    }

    private func scoring(_ report: PerformanceReport) -> some View {
        StatGroup(title: "Scoring") {
            StatRow("Average score", StatText.number(report.averageScore))
            StatRow("Highest score", report.highestScore?.formatted() ?? StatText.unavailable)
            StatRow("Average words", StatText.number(report.averageWords))
            StatRow("Most words", report.mostWords?.formatted() ?? StatText.unavailable)
            StatRow("Average score completion", StatText.percent(report.averageCompletion))
            StatRow("Best score completion", StatText.percent(report.highestCompletion))
            StatRow("Average word completion", StatText.percent(report.wordCompletion))
            StatRow("Full-board success", StatText.percent(report.fullBoardSuccess))
            Expandable(title: "Word and board averages") {
                StatRow("Word length", StatText.number(report.averageLength, places: 2))
                StatRow("Points per word", StatText.number(report.pointsPerWord))
                StatRow("Maximum board score", StatText.number(report.averageMaximum))
            }
        }
    }

    private func efficiency(_ report: PerformanceReport) -> some View {
        StatGroup(title: "Speed & accuracy") {
            StatRow("Submission accuracy", StatText.percent(report.accuracy))
            StatRow("Tile taps per second", StatText.number(report.tapsPerSecond, places: 2))
            StatRow("Average time to first word", StatText.time(report.timeToFirst))
            StatRow("Average gap between words", StatText.time(report.timeBetween))
            StatRow("First full-board word", StatText.time(report.timeToFull))
            Expandable(title: "Misses per game") {
                StatRow("Invalid", StatText.number(report.averageInvalid))
                StatRow("Repeated", StatText.number(report.averageRepeated))
            }
        }
    }

    private func distribution(_ report: PerformanceReport) -> some View {
        StatGroup(title: "Word length") {
            Chart(report.lengths) { item in
                BarMark(x: .value("Letters", "\(item.id)"), y: .value("Words", item.found))
                    .foregroundStyle(Ink.mint).cornerRadius(4)
            }
            .chartYScale(domain: 0...max(1, report.lengths.map(\.found).max() ?? 0))
            .frame(height: 144)
            .padding(.vertical, 14)
            ForEach(report.lengths) { item in
                let count = item.found == 1 ? "1 word" : "\(item.found.formatted()) words"
                Expandable(title: "\(item.id) letters \u{00b7} \(count)") {
                    StatRow("Average per game", StatText.number(item.average, places: 2))
                    StatRow("Share of points", StatText.percent(item.scoreShare))
                    StatRow("Available words found", StatText.percent(item.completion))
                }
            }
        }
    }

    private func progression(_ report: PerformanceReport) -> some View {
        StatGroup(title: "Average round") {
            Text("Cumulative score by percentage of time elapsed")
                .foregroundStyle(Ink.secondary).font(.arena(14))
            Chart(Array(report.progression.enumerated()), id: \.offset) { step, points in
                LineMark(x: .value("Elapsed", Double(step) / 100), y: .value("Points", points))
                    .foregroundStyle(Ink.lime)
            }
            .chartYScale(domain: 0...max(100, report.averageScore ?? 0))
            .chartXScale(domain: 0...1)
            .chartXAxis {
                AxisMarks(values: [0.0, 0.25, 0.5, 0.75, 1.0]) { axis in
                    AxisGridLine()
                    if let fraction = axis.as(Double.self) {
                        let anchor: UnitPoint = fraction == 0 ? .topLeading : fraction == 1 ? .topTrailing : .top
                        AxisValueLabel(anchor: anchor) { Text(fraction, format: .percent) }
                    }
                }
            }
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(height: 170)
            .padding(.vertical, 12)
        }
    }
}

private struct TrendChart: View {
    let samples: [TrendSample]
    let metric: TrendMetric

    private var dates: [Date] {
        guard let first = samples.first?.date, let last = samples.last?.date else { return [] }
        let span = last.timeIntervalSince(first)
        if span < 60 { return [first] }
        if span < 180 || (86_400...259_200).contains(span) { return [first, last] }
        return [first, first.addingTimeInterval(span / 2), last]
    }

    var body: some View {
        let ceiling = max(samples.map(\.value).max() ?? 0, metric == .score ? 100 : metric == .words ? 1 : 0.01)
        let ticks = dates
        let span = (ticks.last ?? .now).timeIntervalSince(ticks.first ?? .now)
        Chart(samples) { sample in
            LineMark(x: .value("Date", sample.date), y: .value(metric.rawValue, sample.value),
                     series: .value("Series", "Per game"))
                .foregroundStyle(Ink.mint)
                .lineStyle(StrokeStyle(lineWidth: 1.6))
            if samples.count < 80 {
                PointMark(x: .value("Date", sample.date), y: .value(metric.rawValue, sample.value))
                    .foregroundStyle(Ink.mint).symbolSize(26)
            }
            if let average = sample.rolling {
                LineMark(x: .value("Date", sample.date), y: .value("Trailing 10", average),
                         series: .value("Series", "Average"))
                    .foregroundStyle(Ink.lime).lineStyle(StrokeStyle(lineWidth: 2.8))
                if samples.count == 10 {
                    PointMark(x: .value("Date", sample.date), y: .value("Trailing 10", average))
                        .foregroundStyle(Ink.lime)
                }
            }
        }
        .chartYScale(domain: 0...ceiling)
        .chartXScale(range: .plotDimension(startPadding: 4, endPadding: 4))
        .chartXAxis {
            AxisMarks(values: ticks) { axis in
                AxisGridLine()
                if let date = axis.as(Date.self) {
                    let anchor: UnitPoint = ticks.count == 1 ? .top : date == ticks.first ? .topLeading :
                        date == ticks.last ? .topTrailing : .top
                    AxisValueLabel(anchor: anchor) {
                        Text(date, format: span < 86_400 ? .dateTime.hour().minute() :
                             span < 31_536_000 ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).year())
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { axis in
                AxisGridLine()
                if let number = axis.as(Double.self) {
                    AxisValueLabel { Text(metric == .completion ? StatText.percent(number) : StatText.number(number)) }
                }
            }
        }
    }
}
