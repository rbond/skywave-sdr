import Foundation
import Network
import Security

enum RemotePairing {
    static func newKey() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw RemoteError.keychain(status) }
        return bytes.map { String(format: "%02X", $0) }.joined()
    }

    static func normalize(_ input: String) throws -> String {
        let key = input.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard key.count == 32, key.allSatisfy({ "0123456789ABCDEF".contains($0) }) else {
            throw RemoteError.invalidKey
        }
        return key
    }

    static func parameters(key input: String) throws -> NWParameters {
        let key = try normalize(input)
        let bytes = stride(from: 0, to: 32, by: 2).map { offset -> UInt8 in
            let start = key.index(key.startIndex, offsetBy: offset)
            let end = key.index(start, offsetBy: 2)
            return UInt8(key[start..<end], radix: 16)!
        }
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        // tls_ciphersuite_t omits the PSK names from its Swift enum; 0x00A8 is
        // TLS_PSK_WITH_AES_128_GCM_SHA256 in Security/CipherSuite.h.
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: 0x00A8)!)
        bytes.withUnsafeBytes { keyBytes in
            Array("Skywave Remote v1".utf8).withUnsafeBytes { identity in
                sec_protocol_options_add_pre_shared_key(options,
                    DispatchData(bytes: keyBytes) as dispatch_data_t,
                    DispatchData(bytes: identity) as dispatch_data_t)
            }
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = false
        parameters.prohibitedInterfaceTypes = [.cellular]
        return parameters
    }

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.skywave.remote.pairing",
         kSecAttrAccount as String: account]
    }

    static func load(account: String) throws -> String? {
        var attributes = query(account)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else { throw RemoteError.keychain(status) }
        return try normalize(key)
    }

    static func save(_ key: String, account: String) throws {
        let data = Data(try normalize(key).utf8)
        let attributes = query(account)
        let status = SecItemUpdate(attributes as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = attributes
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw RemoteError.keychain(added) }
        } else if status != errSecSuccess { throw RemoteError.keychain(status) }
    }

    static func forget(account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw RemoteError.keychain(status) }
    }
}
