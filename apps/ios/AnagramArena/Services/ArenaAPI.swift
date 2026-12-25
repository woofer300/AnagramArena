import Foundation

nonisolated struct ServiceError: LocalizedError, Sendable {
    let status: Int
    let message: String
    var errorDescription: String? { message }
}

nonisolated struct Receipt: Decodable, Sendable { let ok: Bool }

nonisolated struct ArenaAPI: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)
    let root: URL?
    let token: String?
    private let send: Transport

    static var baseURL: URL? {
        let configured = Bundle.main.object(forInfoDictionaryKey: "ArenaAPIURL") as? String
        #if DEBUG
        let address = ProcessInfo.processInfo.environment["ARENA_API_URL"]
            ?? configured.flatMap { $0.isEmpty ? nil : $0 } ?? "http://127.0.0.1:8787/v1"
        #else
        guard let address = configured, address.hasPrefix("https://") else { return nil }
        #endif
        guard let url = URL(string: address), url.host != nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    init(root: URL? = baseURL, token: String? = nil, send: @escaping Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http.statusCode)
    }) {
        self.root = root
        self.token = token
        self.send = send
    }

    func authenticated(_ token: String) -> Self {
        Self(root: root, token: token, send: send)
    }

    func request(_ path: String, query: [URLQueryItem] = []) throws -> URLRequest {
        guard let root else { throw ServiceError(status: 0, message: "Online play isn't configured in this build.") }
        var url = root.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    @concurrent
    func call<T: Decodable & Sendable>(_ path: String, method: String = "GET",
                                       query: [URLQueryItem] = [],
                                       body: (any Encodable & Sendable)? = nil) async throws -> T {
        var request = try request(path, query: query)
        request.httpMethod = method
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, status) = try await send(request)
        try Task.checkCancellation()
        guard (200..<300).contains(status) else {
            let message = try? JSONDecoder().decode([String: String].self, from: data)["error"]
            throw ServiceError(status: status, message: message ?? "The server couldn't complete this request.")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func change(_ path: String, method: String = "POST", body: (any Encodable & Sendable)? = nil) async throws {
        let receipt: Receipt = try await call(path, method: method, body: body)
        guard receipt.ok else { throw URLError(.badServerResponse) }
    }
}
