import Foundation

/// The server treats private snapshots as opaque bytes. The native merge
/// understands phases, optional recordings and individual preference dates.
actor HistoryService: CloudTransport {
    private struct Item: Codable {
        let key: String
        let revision: Int
        let payload: Data

        func decode(for owner: CloudOwner) throws -> CloudItem {
            let value = try PropertyListDecoder().decode(CloudItem.self, from: payload).checked(owner: owner)
            guard value.key == key else { throw MatchError.invalid }
            return value
        }
    }

    private struct Page: Decodable {
        let items: [Item]
        let cursor: Int
        let more: Bool
    }
    private struct Lookup: Decodable { let item: Item? }
    private struct Commit: Decodable { let revision: Int }

    private let api: ArenaAPI
    private let player: String

    init(api: ArenaAPI, player: String) {
        self.api = api
        self.player = player
    }

    func accountID() async throws -> String? { player }

    private func check(_ owner: CloudOwner) throws {
        try Task.checkCancellation()
        guard owner.account == player, owner.player == player, player != Player.guest.id, api.token != nil else {
            throw MatchError.invalid
        }
    }

    func changes(for owner: CloudOwner, since cursor: Data?) async throws -> CloudPage {
        try check(owner)
        let after = cursor.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
        let page: Page = try await api.call("archive", query: [URLQueryItem(name: "after", value: String(after))])
        guard page.cursor >= after, !page.more || page.cursor > after else { throw MatchError.invalid }
        let items = try page.items.map { try $0.decode(for: owner) }
        return CloudPage(items: items, cursor: Data(String(page.cursor).utf8), more: page.more)
    }

    func save(_ items: [CloudItem], for owner: CloudOwner) async throws -> [CloudItem] {
        try check(owner)
        var saved = [CloudItem]()
        for item in items {
            let valid = try item.checked(owner: owner)
            let path = "archive/\(valid.key)"
            for attempt in 0...2 {
                try Task.checkCancellation()
                let lookup: Lookup = try await api.call(path)
                let server = try lookup.item?.decode(for: owner)
                let merged = try server.map { try valid.merging(server: $0) } ?? valid
                if server != merged {
                    let payload = try PropertyListEncoder().encode(merged)
                    let update = Item(key: valid.key, revision: lookup.item?.revision ?? 0, payload: payload)
                    do {
                        let _: Commit = try await api.call(path, method: "PUT", body: update)
                    } catch let error as ServiceError where error.status == 409 && attempt < 2 {
                        continue
                    }
                }
                saved.append(merged)
                break
            }
        }
        return saved
    }
}
