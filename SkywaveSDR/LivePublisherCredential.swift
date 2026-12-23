import Foundation
import Security

enum LiveCredentialError: LocalizedError {
    case invalid, unavailable, missing

    var errorDescription: String? {
        switch self {
        case .invalid: "Use a 16–256 character publisher token containing letters, numbers, dots, dashes, underscores or ~."
        case .unavailable: "Skywave could not access this Mac’s Keychain. Unlock it and try again."
        case .missing: "Save a publisher token for this destination before sharing."
        }
    }
}

protocol LiveCredentialStore {
    func exists() throws -> Bool
    func load() throws -> String
    func save(_ token: String) throws
    func remove() throws
}

/// Credentials are scoped to a single relay. Saving a local token never
/// authorizes sending it to staging or production.
struct LivePublisherCredential: LiveCredentialStore {
    let destination: LiveDestination

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.skywave.sdr.live.publisher",
         kSecAttrAccount as String: destination.host,
         kSecAttrSynchronizable as String: false]
    }

    static func validate(_ token: String) throws -> String {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard (16...256).contains(trimmed.utf8.count), trimmed.unicodeScalars.allSatisfy(allowed.contains)
        else { throw LiveCredentialError.invalid }
        return trimmed
    }

    func exists() throws -> Bool {
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw LiveCredentialError.unavailable }
        return true
    }

    func load() throws -> String {
        var attributes = query
        attributes[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &value)
        if status == errSecItemNotFound { throw LiveCredentialError.missing }
        guard status == errSecSuccess, let data = value as? Data,
              let token = String(data: data, encoding: .utf8) else { throw LiveCredentialError.unavailable }
        return try Self.validate(token)
    }

    func save(_ token: String) throws {
        let data = Data(try Self.validate(token).utf8)
        let update = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw LiveCredentialError.unavailable }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LiveCredentialError.unavailable }
    }
}
