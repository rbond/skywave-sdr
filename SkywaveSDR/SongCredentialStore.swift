import Foundation
import Security

/// A user-supplied key belongs only to this Mac. It never shares the pairing-key
/// format, service, or synchronization behavior used by Skywave Remote.
enum SongCredentialStore {
    private static let service = "com.skywave.sdr.song-details.openai"
    private static let account = "user-api-key"

    static func load() throws -> String? {
        var query = attributes
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            throw SongCredentialError.keychain
        }
        return try normalized(value)
    }

    static func save(_ key: String) throws {
        let value = try normalized(key)
        let update: [String: Any] = [kSecValueData as String: Data(value.utf8)]
        let status = SecItemUpdate(attributes as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = attributes
            item[kSecValueData as String] = Data(value.utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                throw SongCredentialError.keychain
            }
        } else if status != errSecSuccess {
            throw SongCredentialError.keychain
        }
    }

    static func remove() throws {
        let status = SecItemDelete(attributes as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SongCredentialError.keychain
        }
    }

    static func normalized(_ key: String) throws -> String {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 8192,
              value.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw SongCredentialError.invalidKey
        }
        return value
    }

    private static var attributes: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }
}

enum SongCredentialError: LocalizedError, Sendable {
    case invalidKey
    case keychain

    var errorDescription: String? {
        switch self {
        case .invalidKey: "Enter a valid OpenAI API key without spaces or line breaks."
        case .keychain: "Skywave could not access the OpenAI key in this Mac’s Keychain. Unlock your Keychain and try again."
        }
    }
}
