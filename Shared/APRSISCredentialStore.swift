import Combine
import Foundation
import Security

/// A separate credential boundary for Internet logins. Neither implementation
/// writes to connection preferences, feed presets, history or remote snapshots.
@MainActor protocol APRSISCredentialStorage {
    func load(baseCallsign: String) throws -> APRSISPasscode?
    func save(_ passcode: APRSISPasscode, baseCallsign: String) throws
    func remove(baseCallsign: String) throws
}

enum APRSISCredentialError: LocalizedError {
    case keychain
    case unreadable

    var errorDescription: String? {
        switch self {
        case .keychain:
            "Skywave could not access this station’s APRS-IS passcode in Keychain. Unlock this device and try again."
        case .unreadable:
            "The stored APRS-IS passcode could not be read. Remove it and save the issued passcode again."
        }
    }
}

/// Non-synchronizing, device-only storage. Mac and phone use distinct services;
/// changing an SSID retains the credential for the same uppercase base callsign.
@MainActor struct APRSISKeychainCredentialStorage: APRSISCredentialStorage {
    enum Scope {
        case mac, phone
        var service: String {
            switch self {
            case .mac: "com.skywave.sdr.aprs-is.passcodes"
            case .phone: "com.skywave.remote.aprs-is.passcodes"
            }
        }
    }
    let scope: Scope

    /// Kept separate from the Security calls so storage policy can be checked
    /// without reading or writing a user's Keychain.
    func attributes(baseCallsign: String) throws -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: scope.service,
         kSecAttrAccount as String: try APRSISCredentialStore.baseCallsign(baseCallsign),
         kSecAttrSynchronizable as String: false]
    }

    func load(baseCallsign: String) throws -> APRSISPasscode? {
        var query = try attributes(baseCallsign: baseCallsign)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw APRSISCredentialError.keychain }
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8),
              let passcode = try? APRSISPasscode(value) else { throw APRSISCredentialError.unreadable }
        return passcode
    }

    func save(_ passcode: APRSISPasscode, baseCallsign: String) throws {
        let query = try attributes(baseCallsign: baseCallsign)
        let value: [String: Any] = [
            kSecValueData as String: Data(passcode.stringValue.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(value) { _, new in new }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw APRSISCredentialError.keychain }
        } else if status != errSecSuccess { throw APRSISCredentialError.keychain }
    }

    func remove(baseCallsign: String) throws {
        let status = SecItemDelete(try attributes(baseCallsign: baseCallsign) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw APRSISCredentialError.keychain }
    }
}

/// Observable metadata only: passcodes are loaded for login, never published or
/// retained in editable settings. Tests inject memory storage at this boundary.
@MainActor final class APRSISCredentialStore: ObservableObject {
    enum State: Equatable { case unchecked, missing, stored, unavailable }
    @Published private(set) var state = State.unchecked
    @Published private(set) var checkedCallsign: String?
    @Published private(set) var error: String?
    private let storage: any APRSISCredentialStorage

    init(storage: any APRSISCredentialStorage) { self.storage = storage }
    convenience init(scope: APRSISKeychainCredentialStorage.Scope) {
        self.init(storage: APRSISKeychainCredentialStorage(scope: scope))
    }

    static func baseCallsign(_ callsign: String) throws -> String {
        let call = try APRSISCallsign.normalized(callsign)
        return String(call.split(separator: "-")[0])
    }

    var status: String {
        switch state {
        case .unchecked: "No passcode checked for this station."
        case .missing: "No APRS-IS passcode stored for this station."
        case .stored: "Passcode stored for \(checkedCallsign ?? "this station")."
        case .unavailable: "Stored APRS-IS passcode is unavailable."
        }
    }

    func refresh(callsign: String) {
        do { _ = try passcode(callsign: callsign) }
        catch { /* Published metadata explains the failure without a credential. */ }
    }

    func passcode(callsign: String) throws -> APRSISPasscode? {
        do {
            let base = try Self.baseCallsign(callsign)
            let passcode = try storage.load(baseCallsign: base)
            update(base: base, state: passcode == nil ? .missing : .stored, error: nil)
            return passcode
        } catch {
            update(base: try? Self.baseCallsign(callsign), state: .unavailable, error: error.localizedDescription)
            throw error
        }
    }

    /// A fresh read is required immediately before a transmit-capable login.
    /// Missing backing data must fail before services publish an active station.
    func requiredPasscode(callsign: String) throws -> APRSISPasscode {
        guard let passcode = try passcode(callsign: callsign) else {
            throw APRSISConfigurationError.invalid("Enter and save your APRS-IS passcode before connecting with transmit enabled.")
        }
        return passcode
    }

    func save(_ text: String, callsign: String) throws {
        let base = try Self.baseCallsign(callsign)
        let passcode = try APRSISPasscode(text)
        do {
            try storage.save(passcode, baseCallsign: base)
            update(base: base, state: .stored, error: nil)
        } catch {
            update(base: base, state: .unavailable, error: error.localizedDescription)
            throw error
        }
    }

    func remove(callsign: String) throws {
        let base = try Self.baseCallsign(callsign)
        do {
            try storage.remove(baseCallsign: base)
            update(base: base, state: .missing, error: nil)
        } catch {
            update(base: base, state: .unavailable, error: error.localizedDescription)
            throw error
        }
    }

    /// A pure cached blocker for view bodies; refresh on station/mode changes.
    /// Connect always reads again, so a removed or locked credential cannot be
    /// authorized using stale UI metadata.
    func connectionProblem(callsign: String) -> String? {
        guard let base = try? Self.baseCallsign(callsign), checkedCallsign == base else {
            return "Enter and save your APRS-IS passcode before connecting with transmit enabled."
        }
        if state == .unavailable { return error ?? APRSISCredentialError.keychain.localizedDescription }
        return state == .stored ? nil : "Enter and save your APRS-IS passcode before connecting with transmit enabled."
    }

    private func update(base: String?, state: State, error: String?) {
        if checkedCallsign != base { checkedCallsign = base }
        if self.state != state { self.state = state }
        if self.error != error { self.error = error }
    }
}
