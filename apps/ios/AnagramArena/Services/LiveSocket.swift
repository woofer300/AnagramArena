import Foundation

@MainActor
final class LiveSocket: LiveChannel {
    private let request: URLRequest
    private var socket: URLSessionWebSocketTask?
    private var connection: Task<Void, Never>?
    private var queue: AsyncStream<Data>.Continuation?

    init(api: ArenaAPI, id: String, attempt: UUID) throws {
        var request = try api.request("matches/\(id)/live")
        guard let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        parts.scheme = parts.scheme == "https" ? "wss" : "ws"
        request.url = parts.url
        request.setValue(attempt.uuidString, forHTTPHeaderField: "X-Arena-Attempt")
        self.request = request
    }

    func open(_ room: LiveRoom) {
        connection = Task { [weak self, weak room] in
            while !Task.isCancelled, let self, let room, room.phase != .closed {
                let task = URLSession.shared.webSocketTask(with: request)
                socket = task
                task.maximumMessageSize = 64_000
                task.resume()
                do {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        task.sendPing { error in
                            if let error { continuation.resume(throwing: error) }
                            else { continuation.resume() }
                        }
                    }
                    try Task.checkCancellation()
                    let (stream, output) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingOldest(64))
                    queue = output
                    // Serialize writes. A final must never overtake its ready or start packet.
                    let sender = Task {
                        do { for await packet in stream { try await task.send(.data(packet)) } }
                        catch { task.cancel(with: .goingAway, reason: nil) }
                    }
                    defer { output.finish(); sender.cancel() }
                    room.connected(self)
                    while !Task.isCancelled {
                        let data: Data
                        switch try await task.receive() {
                        case .data(let bytes): data = bytes
                        case .string(let text): data = Data(text.utf8)
                        @unknown default: throw MatchError.invalid
                        }
                        await room.receive(data, from: room.friend.id, via: self)
                    }
                } catch {
                    queue = nil
                    task.cancel(with: .goingAway, reason: nil)
                    guard !Task.isCancelled else { return }
                    room.disconnected()
                    guard room.reconnecting else { return }
                    try? await Task.sleep(for: .milliseconds(450))
                }
            }
        }
    }

    func send(_ data: Data) throws {
        guard let queue, case .enqueued = queue.yield(data) else {
            socket?.cancel(with: .goingAway, reason: nil)
            throw URLError(.networkConnectionLost)
        }
    }

    func disconnect() {
        connection?.cancel()
        connection = nil
        queue?.finish()
        queue = nil
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
    }
}
