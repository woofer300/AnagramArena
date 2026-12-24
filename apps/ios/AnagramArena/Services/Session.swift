import AuthenticationServices
import CryptoKit
import Foundation
import Security

nonisolated struct AccountProfile: Codable, Equatable, Sendable {
    let id: String
    let name: String?
    var player: Player? { name.map { Player(id: id, name: $0) } }
}

nonisolated struct LoginResponse: Decodable, Sendable {
    let token: String
    let player: AccountProfile
}

nonisolated struct ArenaSession: Codable, Equatable, Sendable {
    let token: String
    let appleUser: String
    var profile: AccountProfile
}

struct AppleAuthorization {
    let nonce = UUID().uuidString

    func prepare(_ request: ASAuthorizationAppleIDRequest) {
        request.nonce = SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func payload(_ credential: ASAuthorizationAppleIDCredential, deleting: Bool) throws -> [String: String] {
        guard let data = credential.identityToken, let token = String(data: data, encoding: .utf8) else {
            throw MatchError.unavailable
        }
        var fields = ["nonce": nonce, "identityToken": token]
        if deleting {
            guard let code = credential.authorizationCode, let text = String(data: code, encoding: .utf8) else {
                throw MatchError.unavailable
            }
            fields["code"] = text
        }
        return fields
    }
}

/// Isolate credentials by service URL as well as by app. In particular,
/// never send a production session to a local development Worker.
struct SessionVault {
    private let query: [String: Any]

    init(root: URL?) {
        query = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "AnagramArena.session",
            kSecAttrAccount as String: root?.absoluteString ?? "offline",
        ]
    }

    func load() -> ArenaSession? {
        var result: CFTypeRef?
        var read = query
        read[kSecReturnData as String] = true
        guard SecItemCopyMatching(read as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(ArenaSession.self, from: data)
    }

    func store(_ session: ArenaSession?) throws {
        let status: OSStatus
        if let session {
            let values: [String: Any] = [
                kSecValueData as String: try JSONEncoder().encode(session),
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ]
            let updated = SecItemUpdate(query as CFDictionary, values as CFDictionary)
            status = updated == errSecItemNotFound
                ? SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil)
                : updated
        } else {
            status = SecItemDelete(query as CFDictionary)
            if status == errSecItemNotFound { return }
        }
        guard status == errSecSuccess else {
            throw ServiceError(status: 0, message: "Could not update the saved sign-in on this device.")
        }
    }
}
