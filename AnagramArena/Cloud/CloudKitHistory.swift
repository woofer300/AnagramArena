import CloudKit
import Foundation

/// Only this actor touches CloudKit or temporary asset files. SwiftData stays
/// local and can open even when iCloud is signed out or misconfigured.
actor CloudKitHistory: CloudTransport {
    private lazy var container = CKContainer(identifier: "iCloud.com.chrisvoon.AnagramArena")
    private var database: CKDatabase { container.privateCloudDatabase }
    private let recordType = "ArenaArchive"

    func accountID() async throws -> String? {
        switch try await container.accountStatus() {
        case .available: return try await container.userRecordID().recordName
        case .noAccount, .restricted: return nil
        default: throw CKError(.accountTemporarilyUnavailable)
        }
    }

    private func authorize(_ owner: CloudOwner) async throws {
        try Task.checkCancellation()
        guard try await container.userRecordID().recordName == owner.account else {
            throw CKError(.notAuthenticated)
        }
        try Task.checkCancellation()
    }

    func changes(for owner: CloudOwner, since cursor: Data?) async throws -> CloudPage {
        let zone = CKRecordZone.ID(zoneName: owner.zone)
        let token = cursor.flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
        do {
            do {
                var page = try await fetch(owner, zone: zone, token: token)
                page.recreated = cursor != nil && token == nil
                return page
            } catch let error as CKError where error.code == .changeTokenExpired {
                // Another device may have recreated this zone. Reconcile the
                // full local archive, including games no longer on the server.
                var page = try await fetch(owner, zone: zone, token: nil)
                page.recreated = true
                return page
            }
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            try await authorize(owner)
            _ = try await database.save(CKRecordZone(zoneID: zone))
            var page = try await fetch(owner, zone: zone, token: nil)
            page.recreated = true
            return page
        }
    }

    private func fetch(_ owner: CloudOwner, zone: CKRecordZone.ID, token: CKServerChangeToken?) async throws -> CloudPage {
        let page = try await database.recordZoneChanges(inZoneWith: zone, since: token, resultsLimit: 24)
        var items: [CloudItem] = []
        for change in page.modificationResultsByID.values {
            try Task.checkCancellation()
            let record = try change.get().record
            if record.recordType == recordType { items.append(try decode(record, owner: owner)) }
        }
        let cursor = try NSKeyedArchiver.archivedData(withRootObject: page.changeToken, requiringSecureCoding: true)
        return CloudPage(items: items, cursor: cursor, more: page.moreComing)
    }

    private func decode(_ record: CKRecord, owner: CloudOwner) throws -> CloudItem {
        let data: Data
        if let bytes = record["payload"] as? Data {
            data = bytes
        } else if let url = (record["attachment"] as? CKAsset)?.fileURL {
            data = try Data(contentsOf: url)
        } else { throw MatchError.invalid }
        let item = try PropertyListDecoder().decode(CloudItem.self, from: data)
        guard record.recordType == recordType, record.recordID.zoneID.zoneName == owner.zone,
              record.recordID.recordName == item.key else { throw MatchError.invalid }
        return try item.checked(owner: owner)
    }

    func save(_ items: [CloudItem], for owner: CloudOwner) async throws -> [CloudItem] {
        for attempt in 0...2 {
            do { return try await saveBatch(items, owner: owner) }
            catch let error as CKError where error.code == .serverRecordChanged && attempt < 2 {
                // Fetch fresh change tags, including any writes that succeeded
                // in a partially successful batch. Never force an overwrite.
                continue
            }
        }
        throw CKError(.serverRecordChanged)
    }

    private func saveBatch(_ items: [CloudItem], owner: CloudOwner) async throws -> [CloudItem] {
        let zone = CKRecordZone.ID(zoneName: owner.zone)
        let keys = items.map { CKRecord.ID(recordName: $0.key, zoneID: zone) }
        let existing = try await database.records(for: keys)
        var writes: [CKRecord] = []
        var merged: [CloudItem] = []
        var temporary: [URL] = []
        defer { for file in temporary { try? FileManager.default.removeItem(at: file) } }
        for (key, item) in zip(keys, items) {
            try Task.checkCancellation()
            guard let fetched = existing[key] else { throw CKError(.partialFailure) }
            let record: CKRecord
            let value: CloudItem
            switch fetched {
            case .success(let stored):
                record = stored
                let server = try decode(record, owner: owner)
                value = try item.merging(server: server)
                if value == server { merged.append(server); continue }
            case .failure(let error):
                guard (error as? CKError)?.code == .unknownItem else { throw error }
                record = CKRecord(recordType: recordType, recordID: key)
                value = item
            }
            let bytes = try PropertyListEncoder().encode(value)
            if bytes.count < 512 * 1_024 {
                record["payload"] = bytes as NSData
                record["attachment"] = nil
            } else {
                let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                try bytes.write(to: file, options: .atomic)
                temporary.append(file)
                record["payload"] = nil
                record["attachment"] = CKAsset(fileURL: file)
            }
            writes.append(record)
            merged.append(value)
        }
        if !writes.isEmpty {
            try await authorize(owner)
            let response = try await database.modifyRecords(saving: writes, deleting: [],
                                                            savePolicy: .ifServerRecordUnchanged, atomically: false)
            for write in writes {
                guard let result = response.saveResults[write.recordID] else { throw CKError(.partialFailure) }
                _ = try result.get()
            }
        }
        return merged
    }
}
