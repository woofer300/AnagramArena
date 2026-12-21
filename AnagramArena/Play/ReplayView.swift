import Charts
import SwiftUI

struct RoundChart: View {
    private struct Sample: Identifiable {
        let id: Int
        let seconds: Double
        let score: Int
        let series: String
    }
    private let samples: [Sample]
    private let forfeits: [Sample]
    let end: Double
    private let top: Int
    let playback: Playback?

    init(record: MatchRecord, playback: Playback? = nil) {
        let rounds = [record.local, record.rival].compactMap { $0 }
        // A timed chart keeps its scale even when the playable recording ends early.
        end = record.plan.config.timeLimit.map(Double.init) ?? playback?.duration ?? max(rounds.map(\.elapsed).max() ?? 0, 1)
        top = max(rounds.map(\.score).max() ?? 0, 100)
        var points: [Sample] = []
        var markers: [Sample] = []
        for (index, round) in rounds.enumerated() {
            let series = index == 0 ? "You" : "Opponent"
            var score = 0
            points.append(Sample(id: points.count, seconds: 0, score: 0, series: series))
            for hit in round.words {
                score += hit.points
                points.append(Sample(id: points.count, seconds: Double(hit.ms) / 1_000, score: score, series: series))
            }
            let last = Sample(id: points.count, seconds: round.elapsed, score: score, series: series)
            points.append(last)
            if round.forfeited { markers.append(last) }
        }
        samples = points
        forfeits = markers
        self.playback = playback
    }

    var body: some View {
        Chart {
            ForEach(samples) { point in
                LineMark(x: .value("Seconds", point.seconds), y: .value("Points", point.score),
                         series: .value("Player", point.series))
                    .foregroundStyle(point.series == "You" ? Ink.lime : Ink.mint)
                    .interpolationMethod(.stepEnd)
                    .lineStyle(StrokeStyle(lineWidth: 2.4, dash: point.series == "You" ? [] : [5, 3]))
            }
            ForEach(forfeits) { point in
                RuleMark(x: .value("Seconds", point.seconds))
                    .foregroundStyle(Ink.coral)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .accessibilityHidden(true)
                PointMark(x: .value("Seconds", point.seconds), y: .value("Points", point.score))
                    .foregroundStyle(Ink.coral)
                    .symbolSize(54)
                    .accessibilityLabel("\(point.series) forfeited")
                    .accessibilityValue("\(point.seconds.formatted()) seconds, \(point.score) points")
            }
        }
        .chartOverlay { proxy in
            GeometryReader { reader in
                if let playback, let frame = proxy.plotFrame,
                   let x = proxy.position(forX: playback.playhead) {
                    let plot = reader[frame]
                    if !forfeits.contains(where: { $0.seconds == playback.playhead }) {
                        Rectangle().fill(Ink.ivory).frame(width: 1.5, height: plot.height)
                            .position(x: plot.minX + x, y: plot.midY)
                            .allowsHitTesting(false)
                    }
                    Color.clear.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { drag in
                                guard plot.width > 0 else { return }
                                playback.scrubbing(true)
                                playback.playhead = (drag.location.x - plot.minX) / plot.width * end
                            }
                            .onEnded { _ in playback.scrubbing(false) })
                }
            }
        }
        .chartXScale(domain: 0...end)
        .chartYScale(domain: 0...top)
        .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisGridLine()
                if let seconds = value.as(Double.self) {
                    let anchor: UnitPoint = seconds == 0 ? .topLeading : seconds == end ? .topTrailing : .top
                    AxisValueLabel(anchor: anchor) {
                        Text("\(seconds.formatted(.number.precision(.fractionLength(0...1))))s")
                    }
                }
            }
        }
        .accessibilityLabel("Score progression")
    }
}

struct ReplayView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(Arena.self) private var arena
    let match: SavedMatch
    let board: Board
    @State private var playback: Playback?
    @State private var failed = false

    var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width, 500)
            let height = geometry.size.height
            VStack(spacing: 0) {
                HStack {
                    IconKey(symbol: "xmark", label: "Close replay") { dismiss() }
                        .accessibilityIdentifier("closeReplay")
                    Spacer()
                    ArenaCaption(text: "Replay")
                    Spacer()
                    if let playback {
                        IconKey(symbol: playback.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                label: playback.muted ? "Unmute replay" : "Mute replay") { playback.muted.toggle() }
                            .disabled(!arena.preferences.sound)
                    }
                }
                .padding(.horizontal, 12)
                if let playback {
                    let dual = playback.tracks.count == 2
                    let available = height - (dual ? 420 : 340)
                    let tileHeight = dual ? min(63, max(33, available / 4)) : min(76, width * 0.17)
                    let compact = height < 680
                    Spacer(minLength: 0)
                    ForEach(playback.tracks, id: \.player.id) { track in
                        ReplayBoard(track: track, playback: playback, width: width - 24, height: tileHeight,
                                    dual: dual, primary: track.player.id == match.record.me.id)
                            .padding(.bottom, dual ? 8 : 14)
                    }
                    if !dual, match.record.rival != nil, let track = playback.tracks.first {
                        Text(track.player.id == match.record.me.id ? "Opponent replay unavailable" :
                                "Your replay is unavailable. Watching \(track.player.name).")
                            .font(.arena(14)).foregroundStyle(Ink.secondary)
                            .multilineTextAlignment(.center).lineLimit(2).padding(.horizontal, 20)
                    }
                    Spacer(minLength: 0)
                    RoundChart(record: match.record, playback: playback)
                        .accessibilityIdentifier("replayChart")
                        .frame(height: dual ? (compact ? 64 : 86) : min(140, height * 0.17))
                        .padding(.horizontal, 20)
                    Spacer(minLength: 0)
                    PlaybackControls(playback: playback, seconds: match.record.plan.config.seconds)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                } else if failed {
                    EmptyMessage(symbol: "play.slash", title: "Replay unavailable",
                                 detail: "The recording could not be verified. Your results are unaffected.")
                } else {
                    Spacer()
                    ProgressView("Preparing replay")
                    Spacer()
                }
            }
            .padding(.top, 6)
            .frame(width: width, height: height)
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(Ink.ivory).tint(Ink.lime)
        .background { ArenaBackdrop() }
        .task {
            guard playback == nil else { return }
            do {
                let replay = try Playback(match, board: board)
                replay.muted = !arena.preferences.sound
                if phase == .active { replay.toggle() }
                playback = replay
            } catch { failed = true }
        }
        .onChange(of: phase) { _, phase in
            if phase != .active { playback?.pause() }
        }
        .onChange(of: arena.preferences.sound) {
            playback?.muted = !arena.preferences.sound
        }
        .task(id: playback?.playing) {
            guard let playback, playback.playing else { return }
            while playback.playing, !Task.isCancelled {
                let now = ContinuousClock.now
                if let cue = playback.tick(at: now), arena.preferences.sound {
                    Task { await GameAudio.shared.play(cue, requestedAt: now) }
                }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
    }
}

private struct ReplayBoard: View {
    let track: ReplayTrack
    let playback: Playback
    let width: CGFloat
    let height: CGFloat
    let dual: Bool
    let primary: Bool

    var body: some View {
        let ms = playback.ms
        let frame = track.frame(at: ms)
        let count = frame.round.found.count
        let time = !playback.playing && playback.position >= playback.duration
            ? max(frame.motion.tilesEnd, frame.motion.feedbackEnd) : track.origin + .milliseconds(ms)
        let score = Int(frame.motion.score.value(at: time).rounded())
        VStack(spacing: 0) {
            if !dual {
                Text(score.formatted()).font(.numerals(64, weight: .heavy))
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .background { TrackLines().frame(width: width, height: width * 0.72) }
            }
            HStack(spacing: 8) {
                if dual {
                    Text(track.player.name).font(.arenaBold(16)).layoutPriority(-1)
                    Spacer(minLength: 4)
                    Text("\(score.formatted()) pts").font(.numerals(19))
                }
                Text(count == 1 ? "1 word" : "\(count) words").font(.arenaBold(15))
                if let end = frame.round.end {
                    Text(end == .forfeited ? "Forfeit" : "Finished").font(.arenaBold(14))
                        .foregroundStyle(end == .forfeited ? Ink.coral : Ink.secondary)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .foregroundStyle(primary ? Ink.lime : Ink.mint).padding(.horizontal, 6)
            TileBoard(round: frame.round, motion: frame.motion, width: width, compact: true, send: { _ in },
                      playbackTime: time, playbackHeight: height, dual: dual)
        }
        .frame(width: width)
    }
}

private struct PlaybackControls: View {
    @Bindable var playback: Playback
    let seconds: Int

    var body: some View {
        let position = playback.playhead
        let remaining = max(0, (seconds > 0 ? Double(seconds) : playback.duration) - position)
        VStack(spacing: 2) {
            HStack {
                Text(PlayView.clockText(Int(position)))
                Spacer()
                Text("-" + PlayView.clockText(Int(remaining.rounded(.up))))
            }
            .font(.numerals(15)).foregroundStyle(Ink.secondary)
            Slider(value: $playback.playhead, in: 0...playback.duration, onEditingChanged: playback.scrubbing)
            .accessibilityLabel("Playback position")
            HStack {
                Button { playback.seek(position - 5) } label: {
                    Image(systemName: "gobackward.5").frame(width: 48, height: 48)
                }.accessibilityLabel("Back five seconds")
                Spacer()
                Button { playback.toggle() } label: {
                    Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                        .frame(width: 68, height: 54).foregroundStyle(Ink.deep)
                        .background { KeyFace(tone: .lime, radius: 17, depth: 4) }
                }.accessibilityLabel(playback.playing ? "Pause" : "Play").accessibilityIdentifier("playPause")
                Spacer()
                Button { playback.seek(position + 5) } label: {
                    Image(systemName: "goforward.5").frame(width: 48, height: 48)
                }.accessibilityLabel("Forward five seconds")
                Spacer()
                Menu {
                    Picker("Playback speed", selection: $playback.speed) {
                        ForEach([0.5, 1, 2, 4], id: \.self) { value in Text("\(value.formatted())x").tag(value) }
                    }
                } label: {
                    Text("\(playback.speed.formatted())x").font(.numerals(18)).foregroundStyle(Ink.mint)
                        .frame(width: 62, height: 46).background { KeyFace(tone: .dark, radius: 14, depth: 3) }
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 23, weight: .semibold))
        }
    }
}
