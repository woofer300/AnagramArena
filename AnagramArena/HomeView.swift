import SwiftUI

struct BoardRequest: Equatable {
    let size: Int
    let position: Double
}

struct HomeView: View {
    @Binding var size: Int
    @Binding var position: Double
    @Binding var seconds: Int
    @Binding var sound: Bool
    @Binding var haptics: Bool
    let start: (Board) -> Void

    @State private var loaded: (size: Int, index: BoardIndex)?
    @State private var prepared: (request: BoardRequest, board: Board)?
    @State private var failed = false
    @State private var showGuide = false
    @State private var showCustomTime = false

    private let presets = [30, 60, 90, 120]
    private var request: BoardRequest { BoardRequest(size: size, position: position) }
    private var board: Board? { prepared?.request == request ? prepared?.board : nil }

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let width = min(proxy.size.width, 480)
            let compact = height < 680
            VStack(spacing: 0) {
                HStack {
                    IconKey(symbol: "questionmark", label: "How to play") { showGuide = true }
                    Spacer()
                    IconKey(symbol: sound ? "speaker.wave.2.fill" : "speaker.slash.fill",
                            label: "Sound", active: sound) { sound.toggle() }
                        .accessibilityValue(sound ? "On" : "Off")
                        .accessibilityIdentifier("sound")
                    IconKey(symbol: haptics ? "iphone.radiowaves.left.and.right" : "iphone",
                            label: "Haptics", active: haptics) { haptics.toggle() }
                        .accessibilityValue(haptics ? "On" : "Off")
                        .accessibilityIdentifier("haptics")
                }
                Spacer(minLength: 8)
                Image(.wordmark)
                    .resizable()
                    .scaledToFit()
                    .frame(width: width * (compact ? 0.69 : 0.75))
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 4)
                    .accessibilityLabel("Anagram Arena")
                    .background { TrackLines().frame(width: width, height: width * 0.84) }
                Spacer(minLength: 20)
                VStack(spacing: compact ? 12 : 20) {
                    letterOptions(height: compact ? 49 : 55)
                    timeOptions(height: compact ? 49 : 55)
                    scoreSlider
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
        .sensoryFeedback(.selection, trigger: haptics) { _, enabled in enabled }
        .task(id: request) { await prepare(request) }
        .sheet(isPresented: $showCustomTime) {
            TimeEditor(seconds: $seconds, isCustom: isCustomTime)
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
                    option(active: size == count, height: height) { size = count } label: {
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
                    option(active: seconds == value, height: height) { seconds = value } label: {
                        Text("\(value)s").font(.numerals(18))
                    }
                    .accessibilityLabel("\(value) seconds")
                    .accessibilityIdentifier("time.\(value)")
                }
                option(active: seconds == 0, height: height) { seconds = 0 } label: {
                    Image(systemName: "infinity").font(.system(size: 22, weight: .bold))
                }
                .accessibilityLabel("Untimed practice")
                .accessibilityIdentifier("time.practice")
            }
        }
    }

    private func option(active: Bool, height: CGFloat, action: @escaping () -> Void,
                        @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) { label() }
            .buttonStyle(KeyStyle(tone: active ? .ivory : .dark, height: height, radius: 14, depth: 3))
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var scoreSlider: some View {
        let threshold = loaded?.size == size ? loaded?.index.threshold(at: position) : nil
        let value = position == 0 ? "Any" : threshold?.formatted() ?? "\u{2014}"
        return VStack(spacing: 3) {
            HStack {
                Text("Minimum board score").font(.arenaBold(17))
                Spacer()
                Text(value)
                    .font(.numerals(18))
                    .foregroundStyle(Ink.lime)
                    .accessibilityIdentifier("threshold")
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            BoardSlider(position: $position)
                .accessibilityLabel("Minimum board score")
                .accessibilityValue(value)
                .accessibilityIdentifier("boardSlider")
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
                    if let board { start(board) }
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: "play.fill").font(.system(size: 19))
                        Text("Start").font(.arenaBold(26))
                    }
                }
                .buttonStyle(KeyStyle(height: compact ? 60 : 68))
                .disabled(board == nil)
                .accessibilityIdentifier("start")
            }
        }
    }

    private func prepare(_ request: BoardRequest) async {
        guard prepared?.request != request else { return }
        failed = false
        prepared = nil
        do {
            let index: BoardIndex
            if let loaded, loaded.size == request.size {
                index = loaded.index
            } else {
                index = try await BoardLibrary.shared.index(for: request.size)
                try Task.checkCancellation()
                loaded = (request.size, index)
            }
            let board = try await BoardLibrary.shared.board(for: index.pick(at: request.position))
            try Task.checkCancellation()
            prepared = (request, board)
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

private struct BoardSlider: View {
    @Binding var position: Double

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width - 28
            ZStack(alignment: .leading) {
                Capsule().fill(Ink.edge).frame(height: 6)
                Capsule().fill(Ink.lime).frame(width: 14 + width * position, height: 6)
                ForEach(1...3, id: \.self) { marker in
                    Circle().fill(Ink.deep.opacity(0.6)).frame(width: 3, height: 3)
                        .offset(x: 12.5 + width * CGFloat(marker) / 4)
                }
                Circle().fill(Ink.ivory)
                    .frame(width: 28, height: 28)
                    .shadow(color: .black.opacity(0.28), radius: 2, y: 2)
                    .offset(x: width * position)
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                position = min(1, max(0, (value.location.x - 14) / width))
            })
        }
        .frame(height: 44)
        .accessibilityElement()
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 1 : -1
            position = min(1, max(0, (round(position * 100) + Double(step)) / 100))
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
              let value = Int(input), value > 0 else { return nil }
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

private struct PlayGuide: View {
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
                    Text("Tap at least three letters to build a word, then tap Submit. Use each tile once per word. Tap a selected letter to put it back.")
                    Text("Shuffle clears your word and rearranges the bank. Only new words score. There\u{2019}s no penalty for a miss.")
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
                    Text("The maximum is the sum of all possible words. Move the slider right to play boards with more points available.")
                    Text("The clock starts right away. Choose \u{221e} for untimed practice. Leaving the app forfeits your round.")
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

#Preview {
    HomeView(size: .constant(7), position: .constant(0), seconds: .constant(60),
             sound: .constant(true), haptics: .constant(true)) { _ in }
    .foregroundStyle(Ink.ivory)
    .background { ArenaBackdrop() }
    .preferredColorScheme(.dark)
}
