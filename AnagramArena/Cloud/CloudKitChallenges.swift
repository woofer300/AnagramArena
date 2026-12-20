import CloudKit
import Foundation

/// Separate from private history. Use exact record IDs in the public default
/// zone, never a query, a multi-record transaction or a shared archive zone.
final class CloudKitChallenges: ChallengeTransport {
    private lazy var container = CKContainer(identifier: "iCloud.com.chrisvoon.AnagramArena")
    private var database: CKDatabase { container.publicCloudDatabase }
    private let recordType = "ArenaChallenge"
    private let currentAccount: () -> String?
    private var retryAt = Date.distantPast

    init(currentAccount: @escaping () -> String?) {
        self.currentAccount = currentAccount
    }

    private func request<T>(_ operation: () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard Date.now >= retryAt else { throw ChallengeError.retry }
        do { return try await operation() }
        catch let error as CKError {
            if let seconds = error.retryAfterSeconds { retryAt = Date.now.addingTimeInterval(seconds) }
            switch error.code {
            case .notAuthenticated: throw ChallengeError.account
            case .serverRecordChanged: throw ChallengeError.conflict
            default: throw error
            }
        }
    }

    func account() async throws -> String {
        let id = try await request { try await container.userRecordID().recordName }
        guard let current = currentAccount() else { throw ChallengeError.retry }
        guard current == id else { throw ChallengeError.changedAccount }
        return id
    }

    private func creator(of record: CKRecord) async throws -> String {
        guard let creator = record.creatorUserRecordID,
              record.lastModifiedUserRecordID == nil || record.lastModifiedUserRecordID == creator
        else { throw MatchError.invalid }
        if creator.recordName == CKCurrentUserDefaultName { return try await account() }
        return creator.recordName
    }

    private func read(_ name: String) async throws -> (CKRecord, ChallengeBlob)? {
        let id = CKRecord.ID(recordName: name)
        let record: CKRecord
        do { record = try await request { try await database.record(for: id) } }
        catch let error as CKError where error.code == .unknownItem { return nil }
        guard record.recordID == id, record.recordType == recordType,
              record.recordChangeTag != nil, let bytes = record["sealed"] as? Data else { throw MatchError.invalid }
        let owner = try await creator(of: record)
        return (record, ChallengeBlob(creator: owner, sealed: bytes))
    }

    func fetch(_ name: String) async throws -> ChallengeBlob? {
        try await read(name)?.1
    }

    func save(_ blob: ChallengeBlob, named name: String, replacing old: ChallengeBlob?) async throws {
        let record: CKRecord
        if let old {
            guard old.creator == blob.creator, let (stored, current) = try await read(name),
                  current == old else { throw ChallengeError.conflict }
            record = stored
        } else {
            record = CKRecord(recordType: recordType, recordID: CKRecord.ID(recordName: name))
        }
        record["sealed"] = blob.sealed as NSData
        guard try await account() == blob.creator else { throw ChallengeError.changedAccount }
        // The change tag protects updates. The same policy rejects a second
        // creation at a known ID, including simultaneous starts on two phones.
        try await request {
            let changes = try await database.modifyRecords(saving: [record], deleting: [],
                                                           savePolicy: .ifServerRecordUnchanged, atomically: false)
            guard let result = changes.saveResults[record.recordID] else { throw CKError(.partialFailure) }
            let saved = try result.get()
            guard try await creator(of: saved) == blob.creator, currentAccount() == blob.creator
            else { throw ChallengeError.changedAccount }
        }
    }

    func remove(_ name: String, creator: String) async throws {
        guard let (record, blob) = try await read(name) else { return }
        guard blob.creator == creator, try await account() == creator else { throw ChallengeError.changedAccount }
        do { _ = try await request { try await database.deleteRecord(withID: record.recordID) } }
        catch let error as CKError where error.code == .unknownItem { return }
    }
}
