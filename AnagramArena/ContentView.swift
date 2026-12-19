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
        @Bindable var center = arena.center
        ZStack {
            ArenaBackdrop().zIndex(-1)
            switch arena.screen {
            case .menu:
                TabView(selection: $arena.tab) {
                    Tab("Home", systemImage: "house.fill", value: Arena.Tab.home) {
                        HomeView()
                    }
                    .badge(arena.badge)
                    Tab("Friends", systemImage: "person.2.fill", value: Arena.Tab.friends) {
                        if let player = arena.friendProfile { RivalryView(friend: player) }
                        else { FriendsView() }
                    }
                    Tab("Career", systemImage: "chart.bar.fill", value: Arena.Tab.career) {
                        CareerView()
                    }
                }
                .id(arena.me.id)
                .sensoryFeedback(.selection, trigger: arena.tab) { _, _ in arena.preferences.haptics }
            case .setup(let setup):
                SetupView(setup: setup)
            case .online:
                OnlineView()
            case .turn(let id):
                TurnView(id: id)
            case .lobby(let room):
                LiveLobby(room: room)
            case .playing(let session):
                PlayView(session: session, mode: arena.current?.record.plan.mode ?? .solo, live: arena.live)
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
        .sheet(item: $center.sheet) { sheet in sheet }
        .onChange(of: arena.store?.revision, initial: true) { arena.reloadRows() }
        .task(id: arena.preferences.sound && phase != .background) {
            await GameAudio.shared.setActive(arena.preferences.sound && phase != .background)
        }
        .onChange(of: phase, initial: true) { _, phase in
            arena.foreground = phase == .active
            if case .playing(let session) = arena.screen { session.handleScene(phase) }
            if phase == .background, case .lobby(let room) = arena.screen {
                room.cancel()
                arena.home()
            }
            if phase == .active {
                arena.retrySaves()
                arena.routeIfPossible()
                Task { await arena.sync() }
            }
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
