// Used only when SKYWAVE_LIFECYCLE_MEMORY_PAIRING=1.
@MainActor private enum LifecyclePairing {
    private static var keys = [String: String]()
    static func save(_ key: String, account: String) throws {
        precondition(account.hasPrefix("iphone:\(LifecycleEndpoint.name):"))
        keys[account] = try RemotePairing.normalize(key)
    }
    static func load(account: String) throws -> String? { keys[account] }
    static func forget(account: String) throws { keys.removeValue(forKey: account) }
}
