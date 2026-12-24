import SwiftUI

struct BoardRequest: Equatable {
    let size: Int
    let pool: BoardPool
}

struct SetupView: View {
    @Environment(Arena.self) private var arena
    let setup: Setup
    @State private var config: GameConfig
    private var size: Int { config.size }
    private var seconds: Int { config.seconds }
    private var sound: Bool { arena.preferences.sound }
    private var haptics: Bool { arena.preferences.haptics }

    @State private var prepared: (request: BoardRequest, board: Board, rank: Int)?
    @State private var failed = false
    @State private var slowRequest: BoardRequest?
    @State private var showCustomTime = false

    private let presets = [30, 60, 90, 120]
    private var request: BoardRequest { BoardRequest(size: size, pool: config.pool) }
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
                    PoolSlider(selection: $config.pool)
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
        .sensoryFeedback(.selection, trigger: config.pool) { _, _ in haptics }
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
    }

    private func letterOptions(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Letters")
                .font(.arenaBold(17))
            HStack(spacing: 9) {
                ForEach(GameConfig.sizes, id: \.self) { count in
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

    private func startArea(compact: Bool) -> some View {
        let unavailable = setup.mode != .solo && (arena.finding || arena.turns == nil)
        let loading = board == nil && slowRequest == request
        return VStack(spacing: compact ? 10 : 15) {
            if failed {
                Text("Could not load the board").font(.arenaBold(16)).foregroundStyle(Ink.secondary)
            } else if setup.mode == .friend {
                Text("Play together or at different times.").font(.arena(15)).foregroundStyle(Ink.secondary)
            }
            if failed {
                Button("Try again") { Task { await prepare(request) } }
                    .buttonStyle(KeyStyle(height: compact ? 60 : 68))
            } else {
                Button {
                    if let board, let prepared {
                        arena.confirm(setup, config: config, board: board, rank: prepared.rank)
                    }
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: "play.fill").font(.system(size: 19))
                            .opacity(loading ? 0 : 1)
                            .overlay { if loading { ProgressView().controlSize(.small).tint(Ink.deep) } }
                        Text(setup.mode == .solo ? "Start" : "Send invitation").font(.arenaBold(24))
                    }
                }
                .buttonStyle(KeyStyle(height: compact ? 60 : 68, deferDimming: !loading && !unavailable && board == nil))
                .disabled(board == nil || unavailable)
                .task(id: request) { [request] in
                    slowRequest = nil
                    guard board == nil else { return }
                    do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                    if board == nil { slowRequest = request }
                }
                .accessibilityIdentifier("start")
            }
        }
    }

    private func prepare(_ request: BoardRequest) async {
        guard prepared?.request != request else { return }
        failed = false
        prepared = nil
        do {
            let (board, rank) = try await BoardLibrary.shared.prepare(config, excluding: setup.excluding)
            try Task.checkCancellation()
            prepared = (request, board, rank)
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

private struct PoolSlider: View {
    @Binding var selection: BoardPool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let stops = BoardPool.allCases
    private let radius: CGFloat = 16
    private var index: Int { stops.firstIndex(of: selection) ?? 0 }
    private var explanation: String {
        selection == .all
            ? "Randomly chosen from all boards with at least one full-length word."
            : "Randomly chosen from the \(selection.label) highest-scoring boards."
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text("Board selection")
                Spacer(minLength: 0)
                // Replace both labels so new strings never draw at the previous stop's origin.
                Text(selection.title)
                    .id(selection)
                    .font(.numerals(19))
                    .foregroundStyle(Ink.lime)
                    .accessibilityIdentifier("threshold")
            }
            .font(.arenaBold(17))
            .lineLimit(1).minimumScaleFactor(0.8)
            GeometryReader { proxy in
                let pitch = max(1, proxy.size.width - 2 * radius) / CGFloat(stops.count - 1)
                let offset = CGFloat(index) * pitch
                ZStack(alignment: .leading) {
                    Capsule().fill(Ink.edge).frame(height: 6)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Ink.lime).frame(width: offset)
                        }
                        .padding(.horizontal, radius)
                    ForEach(stops.indices, id: \.self) { i in
                        Circle().fill(i <= index ? Ink.lime : Ink.secondary)
                            .frame(width: 11, height: 11)
                            .overlay { Circle().fill(Ink.deep).frame(width: 5, height: 5) }
                            .offset(x: radius - 5.5 + CGFloat(i) * pitch)
                    }
                    KeyFace(tone: .ivory, radius: radius, depth: 3)
                        .frame(width: radius * 2, height: radius * 2)
                        .overlay {
                            HStack(spacing: 3) {
                                ForEach(0..<3) { _ in
                                    Capsule().fill(Ink.surface).frame(width: 2, height: 12)
                                }
                            }
                            .padding(.bottom, 3)
                        }
                        .offset(x: offset)
                }
                .frame(height: 44)
                .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: index)
                .overlay(alignment: .topLeading) {
                    ForEach(stops.indices, id: \.self) { i in
                        Text(stops[i].label)
                            .font(.arenaBold(14))
                            .foregroundStyle(i == index ? Ink.lime : Ink.secondary)
                            .fixedSize()
                            .position(x: radius + CGFloat(i) * pitch, y: 53)
                    }
                }
                .frame(height: 64, alignment: .top)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    select(Int(((drag.location.x - radius) / pitch).rounded()))
                })
            }
            .frame(height: 64)
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("poolSlider")
            .accessibilityLabel("Board selection")
            .accessibilityValue(selection.title)
            .accessibilityHint(explanation)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: select(index + 1)
                case .decrement: select(index - 1)
                @unknown default: break
                }
            }
            Text(explanation)
                .id(selection)
                .font(.arena(15))
                .foregroundStyle(Ink.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2, reservesSpace: true)
                .minimumScaleFactor(0.85)
                .padding(.top, 3)
        }
    }

    private func select(_ position: Int) {
        let next = stops[min(max(0, position), stops.count - 1)]
        if selection != next { selection = next }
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
