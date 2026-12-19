import Foundation
import SwiftUI
import Testing
import UIKit
@testable import AnagramArena

@MainActor
func render<V: View>(_ view: V, name: String, width: CGFloat = 375, height: CGFloat = 647) async throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.overrideUserInterfaceStyle = .dark
    window.tintColor = UIColor(named: "AccentColor")
    let root = UIViewController()
    window.rootViewController = root
    window.isHidden = false
    defer { window.isHidden = true }
    let controller = UIHostingController(rootView: view.foregroundStyle(Ink.ivory)
        .tint(Ink.lime).background { ArenaBackdrop() }.preferredColorScheme(.dark))
    controller.safeAreaRegions = []
    root.addChild(controller)
    root.view.addSubview(controller.view)
    controller.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
    controller.didMove(toParent: root)
    controller.view.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(340))
    let image = UIGraphicsImageRenderer(size: controller.view.bounds.size).image { _ in
        controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
    }
    #expect(image.size == CGSize(width: width, height: height))
    Attachment.record(try #require(image.pngData()), named: "\(name).png")
}

struct LiveTests {
    @Test func deadlineUsesLowestLatencyAndRejectsDuplicateSamples() throws {
        var samples = ClockSamples()
        for i in 0..<5 {
            let sent = Double(i)
            let echo = sent + 120 + (i == 3 ? 0.02 : 0.1)
            samples.probe(at: sent)
            let stale = samples.receive(echo: sent - 1, peer: echo, now: sent + 0.1)
            let accepted = samples.receive(echo: sent, peer: echo, now: sent + (i == 3 ? 0.04 : 0.5))
            let duplicate = samples.receive(echo: sent, peer: echo, now: sent + 0.2)
            #expect(!stale && accepted && !duplicate)
        }
        let start = try #require(samples.start(now: 5))
        #expect(abs(start.peer - start.local - 120) < 0.0001)
        #expect(start.local > 8)
    }

    @Test func progressAndPacketLimits() throws {
        let plan = testMatch(.live).record.plan
        let valid = LiveProgress(sequence: 2, score: 200, count: 2)
        #expect(valid.follows(.zero, plan: plan))
        #expect(!valid.follows(valid, plan: plan))
        #expect(!LiveProgress(sequence: 1, score: 300, count: 3).follows(valid, plan: plan))
        #expect(!LiveProgress(sequence: 3, score: Int.max, count: 3).follows(valid, plan: plan))
        #expect(!LiveProgress(sequence: 3, score: 300, count: Int.max).follows(valid, plan: plan))
        let update = try LivePacket(id: plan.id, message: .progress(valid)).encoded()
        #expect(update.count < 1_000)
        #expect(throws: MatchError.self) { try LivePacket.decode(Data(repeating: 0, count: 64_001)) }
        let start = Date.now
        let round = SharedRound(result: Performance(start: start, elapsedMS: 60_000),
                                tape: Data(repeating: 1, count: MatchWire.capacity))
        let final = try LivePacket.final(id: plan.id, round: round)
        guard case .result(let bytes) = try LivePacket.decode(final).message else {
            Issue.record("Missing final")
            return
        }
        let recovered = try MatchWire.decode(SharedRound.self, from: bytes)
        #expect(recovered.tape == nil && recovered.result == round.result)
    }

    @Test @MainActor func interruptedDeliveryNeverInventsAnOpponent() throws {
        let store = try MatchStore(container: MatchStore.open(inMemory: true), scope: "live")
        var match = testMatch(.live)
        try match.record.begin()
        try match.record.finish(Performance(start: .now, elapsedMS: 60_000))
        try store.save(match)
        try store.recoverUnfinished()
        let restored = try #require(try store.summary(match.record.id))
        #expect(restored.phase == .interrupted && restored.outcome == nil && restored.rival == nil)
        #expect(restored.local == match.record.local)
    }

    @Test @MainActor func compactLivePlay() async throws {
        let config = GameConfig(size: 8)
        let (board, rank) = try await BoardLibrary.shared.prepare(config)
        let plan = MatchPlan(mode: .live, config: config, board: board, percentile: rank)
        let friend = Player(id: "friend", name: "The Longest Nickname In The Arena")
        let room = LiveRoom(me: challenger, friend: friend, plan: plan, board: board)
        let session = PlaySession(board: board, seconds: 60, homes: plan.homes)
        try await render(PlayView(session: session, mode: .live, live: room), name: "Compact live HUD")
        try await render(LiveLobby(room: room).environment(Arena()), name: "Live lobby")
    }
}
