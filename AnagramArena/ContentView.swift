//
//  ContentView.swift
//  AnagramArena
//
//  Created by Chris Voon on 12/17/26.
//

import SwiftUI

struct ContentView: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arena = Arena()

    var body: some View {
        ZStack {
            ArenaBackdrop().zIndex(-1)
            switch arena.screen {
            case .menu:
                TabView(selection: $arena.tab) {
                    Tab("Home", systemImage: "house.fill", value: Arena.Tab.home) {
                        HomeView()
                    }
                    Tab("Career", systemImage: "chart.bar.fill", value: Arena.Tab.career) {
                        CareerView()
                    }
                }
                .sensoryFeedback(.selection, trigger: arena.tab) { _, _ in arena.preferences.haptics }
            case .setup(let setup):
                SetupView(setup: setup)
            case .playing(let session):
                PlayView(session: session)
                    .disabled(session.round.end != nil)
                    .allowsHitTesting(session.round.end == nil)
                    .transition(.opacity)
                    .task(id: phase == .active ? session.resultsAt : nil) {
                        await showResults(for: session)
                    }
            case .results(let match, let board):
                ResultsView(match: match, board: board)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 16)))
                    .zIndex(1)
            }
        }
        .environment(arena)
        .foregroundStyle(Ink.ivory)
        .tint(Ink.lime)
        .preferredColorScheme(.dark)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.45), trigger: arena.taps)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.9), trigger: arena.accents)
        .task { arena.launch() }
        .task(id: arena.preferences.sound && phase != .background) {
            await GameAudio.shared.setActive(arena.preferences.sound && phase != .background)
        }
        .onChange(of: phase) { _, phase in
            if case .playing(let session) = arena.screen { session.handleScene(phase) }
            if phase == .active { arena.retrySaves() }
        }
        .alert("Anagram Arena", isPresented: Binding(get: { arena.issue != nil }, set: { if !$0 { arena.issue = nil } })) {
            Button("OK") { arena.retrySaves() }
        } message: {
            Text(arena.issue ?? "")
        }
    }

    private func showResults(for session: PlaySession) async {
        guard phase == .active, let time = session.resultsAt else { return }
        if time > .now {
            do { try await Task.sleep(until: time, clock: .continuous) }
            catch { return }
        }
        guard !Task.isCancelled, phase == .active, case .playing(let current) = arena.screen, current === session,
              let match = arena.current, match.record.canReview else { return }
        arena.feedback(.finish)
        withAnimation(.easeInOut(duration: 0.32)) {
            arena.screen = .results(match, session.round.board)
        }
    }
}

#Preview {
    ContentView()
}
