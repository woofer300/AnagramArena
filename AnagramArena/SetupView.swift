import SwiftUI

struct BoardRequest: Equatable {
    let size: Int
    let minimum: Quality
}

struct SetupView: View {
    @Environment(Arena.self) private var arena
    let setup: Setup
    @State private var config: GameConfig
    private var size: Int { config.size }
    private var seconds: Int { config.seconds }
    private var sound: Bool { arena.preferences.sound }
    private var haptics: Bool { arena.preferences.haptics }

    @State private var prepared: (request: BoardRequest, board: Board, percentile: Double)?
    @State private var failed = false
    @State private var showGuide = false
    @State private var showCustomTime = false

    private let presets = [30, 60, 90, 120]
    private var request: BoardRequest { BoardRequest(size: size, minimum: config.minimum) }
    private var board: Board? { prepared?.request == request ? prepared?.board : nil }

    init(setup: Setup) {
        self.setup = setup
        _config = State(initialValue: setup.config)
    }

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let width = min(proxy.size.width, 480)
            let compact = height < 680
            VStack(spacing: 0) {
                HStack {
                    IconKey(symbol: "chevron.left", label: "Back", action: arena.home)
                    IconKey(symbol: "questionmark", label: "How to play") { showGuide = true }
                    Spacer()
                    IconKey(symbol: sound ? "speaker.wave.2.fill" : "speaker.slash.fill",
                            label: "Sound", active: sound) { arena.preferences.sound.toggle() }
                        .accessibilityValue(sound ? "On" : "Off")
                        .accessibilityIdentifier("sound")
                    IconKey(symbol: haptics ? "iphone.radiowaves.left.and.right" : "iphone",
                            label: "Haptics", active: haptics) { arena.preferences.haptics.toggle() }
                        .accessibilityValue(haptics ? "On" : "Off")
                        .accessibilityIdentifier("haptics")
                }
                Spacer(minLength: 8)
                VStack(spacing: 8) {
                    Wordmark(width: width * (compact ? 0.48 : 0.60))
                    VStack(spacing: 0) {
                        Text(setup.mode.title).font(.arenaBold(19))
                        if let friend = setup.opponent {
                            Text(friend.name).font(.arenaBold(17)).foregroundStyle(Ink.mint)
                                .lineLimit(1).minimumScaleFactor(0.75)
                        }
                    }
                }
                Spacer(minLength: 20)
                VStack(spacing: compact ? 12 : 20) {
                    letterOptions(height: compact ? 49 : 55)
                    timeOptions(height: compact ? 49 : 55)
                    qualityOptions(height: compact ? 46 : 52)
                }
                Spacer(minLength: 14)
                startArea(compact: compact)
            }
            .padding(.horizontal, width * 0.064)
            .padding(.top, 10)
            .padding(.bottom, compact ? 18 : 24)
            .frame(width: width, height: height)
            .frame(maxWidth: .infinity)
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .sensoryFeedback(.selection, trigger: size) { _, _ in haptics }
        .sensoryFeedback(.selection, trigger: seconds) { _, _ in haptics }
        .sensoryFeedback(.selection, trigger: config.minimum) { _, _ in haptics }
        .sensoryFeedback(.selection, trigger: haptics) { _, enabled in enabled }
        .onChange(of: config) { _, value in
            if setup.mode == .solo { arena.preferences.solo = value }
        }
        .task(id: request) { await prepare(request) }
        .sheet(isPresented: $showCustomTime) {
            TimeEditor(seconds: $config.seconds, isCustom: isCustomTime)
                .presentationDetents([.height(268)])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showGuide) { PlayGuide() }
    }

    private func letterOptions(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Letters")
                .font(.arenaBold(17))
            HStack(spacing: 9) {
                ForEach(6...8, id: \.self) { count in
                    option(active: size == count, height: height) { config.size = count } label: {
                        Text("\(count)").font(.numerals(24, weight: .heavy))
                    }
                    .accessibilityLabel("\(count) letters")
                    .accessibilityIdentifier("size.\(count)")
                }
            }
        }
    }

    private var isCustomTime: Bool { seconds > 0 && !presets.contains(seconds) }

    private func timeOptions(height: CGFloat) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(seconds == 0 ? "Untimed practice" : "Time limit")
                    .font(.arenaBold(17))
                    .layoutPriority(1)
                Spacer()
                Button { showCustomTime = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "pencil").font(.system(size: 14, weight: .bold))
                        Text(isCustomTime ? "\(seconds)s" : "Custom")
                            .font(.arenaBold(15))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    .foregroundStyle(isCustomTime ? Ink.lime : Ink.mint)
                    .frame(minHeight: 38)
                    .contentShape(.rect)
                }
                .accessibilityLabel("Custom time")
                .accessibilityIdentifier("time.custom")
            }
            HStack(spacing: 7) {
                ForEach(presets, id: \.self) { value in
                    option(active: seconds == value, height: height) { config.seconds = value } label: {
                        Text("\(value)s").font(.numerals(18))
                    }
                    .accessibilityLabel("\(value) seconds")
                    .accessibilityIdentifier("time.\(value)")
                }
                if setup.mode == .solo {
                    option(active: seconds == 0, height: height) { config.seconds = 0 } label: {
                        Image(systemName: "infinity").font(.system(size: 22, weight: .bold))
                    }
                    .accessibilityLabel("Untimed practice")
                    .accessibilityIdentifier("time.practice")
                }
            }
        }
    }

    private func option(active: Bool, height: CGFloat, action: @escaping () -> Void,
                        @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) { label() }
            .buttonStyle(KeyStyle(tone: active ? .ivory : .dark, height: height, radius: 14, depth: 3))
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func qualityOptions(height: CGFloat) -> some View {
        VStack(spacing: 10) {
            HStack {
                Text("Board quality").font(.arenaBold(17))
                Spacer()
                Text(config.minimum.preset)
                    .font(.arenaBold(17))
                    .foregroundStyle(Ink.lime)
                    .accessibilityIdentifier("threshold")
            }
            HStack(spacing: 6) {
                ForEach(Quality.allCases, id: \.self) { quality in
                    option(active: config.minimum == quality, height: height) {
                        config.minimum = quality
                    } label: {
                        Text(quality == .sparse ? "Any" : quality.range)
                            .font(.arenaBold(15)).padding(.horizontal, 3)
                    }
                    .accessibilityLabel("\(quality.preset), \(quality.range)")
                    .accessibilityIdentifier("quality.\(quality.rawValue)")
                }
            }
        }
    }

    private func startArea(compact: Bool) -> some View {
        VStack(spacing: compact ? 10 : 15) {
            HStack(spacing: 8) {
                if let board {
                    Image(systemName: "trophy.fill").foregroundStyle(Ink.lime)
                    Text(board.preview).accessibilityIdentifier("boardPreview")
                } else if failed {
                    Text("Could not load the board")
                } else {
                    ProgressView().controlSize(.small)
                    Text("Preparing board")
                }
            }
            .font(.arenaBold(16))
            .foregroundStyle(Ink.secondary)
            .frame(height: 23)
            if failed {
                Button("Try again") { Task { await prepare(request) } }
                    .buttonStyle(KeyStyle(height: compact ? 60 : 68))
            } else {
                Button {
                    if let board, let prepared {
                        arena.confirm(setup, config: config, board: board, percentile: prepared.percentile)
                    }
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: "play.fill").font(.system(size: 19))
                        Text(setup.mode == .solo ? "Start" : "Send invitation").font(.arenaBold(24))
                    }
                }
                .buttonStyle(KeyStyle(height: compact ? 60 : 68))
                .disabled(board == nil || (setup.mode.isAsync && (arena.finding || arena.turns == nil)))
                .accessibilityIdentifier("start")
            }
        }
    }

    private func prepare(_ request: BoardRequest) async {
        guard prepared?.request != request else { return }
        failed = false
        prepared = nil
        do {
            let (board, percentile) = try await BoardLibrary.shared.prepare(config, excluding: setup.excluding)
            try Task.checkCancellation()
            prepared = (request, board, percentile)
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

struct TimeEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var seconds: Int
    let isCustom: Bool
    @State private var input = ""
    @FocusState private var focused: Bool

    static func parse(_ input: String) -> Int? {
        guard input.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(input), value > 0, value <= Int.max / 1_000 else { return nil }
        return value
    }

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                Text("Custom time").font(.arenaBold(23))
                Spacer()
                IconKey(symbol: "xmark", label: "Cancel") { dismiss() }
            }
            HStack {
                TextField("Whole seconds", text: $input)
                    .keyboardType(.numberPad)
                    .font(.numerals(24))
                    .focused($focused)
                    .accessibilityIdentifier("secondsInput")
                    .onSubmit(save)
                Text("seconds").font(.arena(16)).foregroundStyle(Ink.secondary)
            }
            .padding(16)
            .background { RoundedRectangle(cornerRadius: 14).fill(Ink.deep) }
            Button("Set time", action: save)
                .buttonStyle(KeyStyle(height: 58))
                .disabled(Self.parse(input) == nil)
                .accessibilityIdentifier("setTime")
        }
        .foregroundStyle(Ink.ivory)
        .padding(.horizontal, 24)
        .presentationBackground(Ink.surface)
        .onAppear {
            if isCustom { input = String(seconds) }
            focused = true
        }
    }

    private func save() {
        guard let value = Self.parse(input) else { return }
        seconds = value
        dismiss()
    }
}

struct PlayGuide: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("How to play").font(.arenaBold(26))
                Spacer()
                IconKey(symbol: "xmark", label: "Done") { dismiss() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Tap three or more tiles, then Submit. Tap a selected tile to put it back.")
                    Text("Shuffle clears your word and mixes the tiles. Only new words score. No penalties.")
                    Text("Points per word").font(.arenaBold(20))
                    VStack(spacing: 10) {
                        ForEach(3...8, id: \.self) { length in
                            HStack {
                                Text("\(length) letters")
                                Spacer()
                                Text(Scoring.points(for: length).formatted())
                                    .font(.numerals(18)).foregroundStyle(Ink.lime)
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .background { RoundedRectangle(cornerRadius: 16).fill(Ink.deep.opacity(0.6)) }
                    Text("The maximum counts every possible word. Top 3% picks from the highest-scoring 3% of boards with that many letters.")
                    Text("The clock starts right away. At zero, your selected letters are submitted. Choose \u{221e} for untimed practice.")
                    Text("Leaving the app ends the round without submitting. Return to see your results.")
                }
                .font(.arena(17))
                .lineSpacing(3)
            }
        }
        .padding(24)
        .foregroundStyle(Ink.ivory)
        .presentationBackground(Ink.surface)
    }
}
