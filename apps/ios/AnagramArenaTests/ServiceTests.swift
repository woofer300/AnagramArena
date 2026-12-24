import Foundation
import Testing
@testable import AnagramArena

private actor ArchiveWorker {
    var puts = 0
    var payload: String?
    let competing: String

    init(_ competing: CloudItem) throws {
        self.competing = try PropertyListEncoder().encode(competing).base64EncodedString()
    }

    func handle(_ request: URLRequest) throws -> (Data, Int) {
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer example")
        let url = try #require(request.url)
        if request.httpMethod == "PUT" {
            puts += 1
            let data = try #require(request.httpBody)
            let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            if puts == 1 {
                #expect(body["revision"] as? Int == 0)
                payload = competing
                return (Data(#"{"error":"changed"}"#.utf8), 409)
            }
            #expect(body["revision"] as? Int == 1)
            payload = try #require(body["payload"] as? String)
            return (Data(#"{"revision":2}"#.utf8), 200)
        }
        let row: [String: Any] = ["revision": puts, "payload": payload ?? "", "key": "preferences"]
        if url.path == "/v1/archive" {
            #expect(url.query == "after=1")
            return (try JSONSerialization.data(withJSONObject: ["items": [row], "cursor": 2, "more": false]), 200)
        }
        #expect(url.path == "/v1/archive/preferences")
        if payload == nil { return (Data(#"{"item":null}"#.utf8), 200) }
        return (try JSONSerialization.data(withJSONObject: ["item": row]), 200)
    }
}

struct ServiceTests {
    @Test func historyMergesCompetingDeviceOnConditionalWrite() async throws {
        var local = PreferenceState(), remote = PreferenceState()
        local.sound = false
        local.soundChanged = .now
        remote.haptics = false
        remote.hapticsChanged = .now
        let worker = try ArchiveWorker(.settings(remote))
        let api = ArenaAPI(root: URL(string: "https://arena.test/v1"), token: "example") { try await worker.handle($0) }
        let owner = CloudOwner(account: "p1", player: "p1")
        let service = HistoryService(api: api, player: "p1")
        let saved = try await service.save([.settings(local)], for: owner)
        #expect(saved == [.settings(local.merging(server: remote))])
        #expect(await worker.puts == 2)
        let page = try await service.changes(for: owner, since: Data("1".utf8))
        #expect(page.items == saved && page.cursor == Data("2".utf8))
        await #expect(throws: MatchError.self) {
            try await service.save([.settings(local)], for: CloudOwner(account: "p2", player: "p2"))
        }
        #expect(await worker.puts == 2)
    }

    @Test func unconfiguredServiceAndGuestCannotUpload() async throws {
        let api = ArenaAPI(root: nil)
        #expect(throws: ServiceError.self) { try api.request("me") }
        let guest = Player.guest.id
        let service = HistoryService(api: api, player: guest)
        await #expect(throws: MatchError.self) {
            try await service.changes(for: CloudOwner(account: guest, player: guest), since: nil)
        }
    }
}
