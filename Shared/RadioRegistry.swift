import Foundation

enum RadioRegistryError: Error, LocalizedError {
    case identity, inventory, busy, associationWhileActive
    var errorDescription: String? {
        switch self {
        case .identity: "This connection has no usable radio identity or cannot be associated with that radio."
        case .inventory: "The saved radio inventory is unavailable or full. Existing records were preserved."
        case .busy: "A conflicting session owns this radio or connection. Stop it and wait for cleanup."
        case .associationWhileActive: "Stop sessions on both radios before changing their connection association."
        }
    }
}

enum RadioLeaseAccess: Sendable { case observation, control, exclusive }
struct RadioConnectionLease: Identifiable, Sendable {
    let id: UUID
    var radioID: UUID?
    let endpointID: String
    let driver: PhysicalRadioDriver
    let access: RadioLeaseAccess
    let ambiguousKenwoodInterface: Bool
    var parentID: UUID? = nil
}

enum RadioConnectionIdentity {
    static func kenwoodUSB(_ portID: String) -> String { "kenwood-usb:\(portID)" }
    static func kenwoodBluetooth(_ id: UUID) -> String { "kenwood-bt:\(id.uuidString.lowercased())" }
    static func bluetoothUUID(address: [UInt8]) -> UUID? {
        guard address.count == 6, address.contains(where: { $0 != 0 }) else { return nil }
        return UUID(uuidString: "00000000-0000-0000-0000-" + address.map { String(format: "%02x", $0) }.joined())
    }
    static func kenwoodPort(_ portID: String) -> RadioEndpoint {
        if portID.hasPrefix("bluetooth:") {
            return .init(id: "kenwood-alias:\(portID)", kind: .bluetoothClassic, label: "Kenwood Bluetooth serial alias")
        }
        for prefix in ["kenwood-bluetooth:", "kenwood-bluetooth-gps:"] where portID.hasPrefix(prefix) {
            if let id = UUID(uuidString: String(portID.dropFirst(prefix.count))) {
                return .init(id: kenwoodBluetooth(id), kind: .bluetoothClassic, label: "Kenwood Bluetooth", capabilities: [.packets, .control, .gps])
            }
            return .init(id: "kenwood-unresolved:\(portID)", kind: .bluetoothClassic, label: "Unresolved Kenwood Bluetooth")
        }
        return .init(id: kenwoodUSB(portID), kind: .usbSerial, label: "Kenwood USB", capabilities: [.packets, .control, .gps])
    }
}

/// One authority for physical identity and connection ownership on both apps.
/// Synchronous locking permits use by native SDR workers without crossing the
/// main actor. UI observers receive change notifications on their own actor.
final class RadioRegistry: @unchecked Sendable {
    static let shared = RadioRegistry()
    static let changed = Notification.Name("SkywavePhysicalRadioRegistryChanged")
    private let lock = NSRecursiveLock()
    private let defaults: UserDefaults
    private let key = "PhysicalRadioInventory.v1" // loads the first Ferrite milestone unchanged
    private var stored: PhysicalRadioInventory
    private var reservations: [UUID: RadioConnectionLease] = [:]
    private var pendingRelease: Set<UUID> = []
    let storageProblem: Bool
    var inventory: PhysicalRadioInventory { lock.withLock { stored } }
    var leases: [RadioConnectionLease] { lock.withLock { Array(reservations.values) } }

    init(preferences: UserDefaults = .standard) {
        defaults = preferences
        if let data = preferences.data(forKey: key) {
            if data.count <= 2_000_000, let inventory = try? JSONDecoder().decode(PhysicalRadioInventory.self, from: data), inventory.valid {
                stored = inventory; storageProblem = false
            } else { stored = .init(); storageProblem = true }
        } else { stored = .init(); storageProblem = false }
    }
    static func using(_ preferences: UserDefaults) -> RadioRegistry {
        preferences === UserDefaults.standard ? .shared : RadioRegistry(preferences: preferences)
    }
    private func publish() { NotificationCenter.default.post(name: Self.changed, object: self) }
    private func save(_ next: PhysicalRadioInventory) throws {
        guard !storageProblem, next.valid, let data = try? JSONEncoder().encode(next.persistentCopy) else { throw RadioRegistryError.inventory }
        guard next != stored else { return }
        stored = next; defaults.set(data, forKey: key)
    }
    func radio(for endpointID: String) -> PhysicalRadio? {
        lock.withLock { stored.radios.first { $0.endpoints.contains { $0.id == endpointID } } }
    }
    @discardableResult func identify(endpoint: RadioEndpoint, driver: PhysicalRadioDriver, identity: String,
        name: String, firmware: String = "", evidence: RadioIdentityEvidence, leaseID: UUID? = nil) throws -> UUID {
        var didChange = false
        let result: UUID = try lock.withLock {
            guard !storageProblem else { throw RadioRegistryError.inventory }
            var next = stored
            let radioID = try next.register(endpoint: endpoint, driver: driver, identity: identity, name: name, firmware: firmware, evidence: evidence)
            didChange = next != stored
            if let owner = reservations.values.first(where: { $0.endpointID == endpoint.id }), owner.id != leaseID,
               owner.radioID != radioID { throw RadioRegistryError.busy }
            if let leaseID, var lease = reservations[leaseID] {
                guard lease.endpointID == endpoint.id, lease.driver == driver else { throw RadioRegistryError.identity }
                lease.radioID = radioID
                guard !reservations.values.contains(where: { $0.id != leaseID && conflicts(lease, $0, inventory: next) }) else { throw RadioRegistryError.busy }
                try save(next); reservations[leaseID] = lease
            } else { try save(next) }
            return radioID
        }
        if didChange { publish() }; return result
    }
    @discardableResult func registerKenwood(_ endpoint: RadioEndpoint) throws -> UUID {
        // Preserve a previously explicit association, using this endpoint's own
        // identity proof as an alias rather than splitting the physical record.
        var endpoint = endpoint
        let previous = radio(for: endpoint.id)?.endpoints.first { $0.id == endpoint.id }
        if ["Kenwood USB", "Kenwood Bluetooth", "Kenwood USB audio"].contains(endpoint.label), let previous {
            endpoint.label = previous.label
        }
        let proof = endpoint.identityKey ?? previous?.identityKey ?? endpoint.id
        return try identify(endpoint: endpoint, driver: .kenwood, identity: proof,
            name: "Kenwood TH-D74", evidence: .connectionIdentity)
    }
    func prefer(_ endpointID: String, radioID: UUID) {
        lock.withLock { var next = stored; next.prefer(endpointID, for: radioID); try? save(next) }
        publish()
    }
    func associateKenwood(_ first: UUID, _ second: UUID) throws {
        try lock.withLock {
            guard !reservations.values.contains(where: { $0.radioID == first || $0.radioID == second }) else { throw RadioRegistryError.associationWhileActive }
            var next = stored; try next.associateKenwood(first, second); try save(next)
        }
        publish()
    }
    func separateKenwoodEndpoint(_ endpointID: String) throws {
        try lock.withLock {
            guard let radio = stored.radios.first(where: { $0.endpoints.contains { $0.id == endpointID } }) else { throw RadioRegistryError.identity }
            guard !reservations.values.contains(where: { $0.radioID == radio.id }) else { throw RadioRegistryError.associationWhileActive }
            var next = stored; try next.separateKenwoodEndpoint(endpointID); try save(next)
        }
        publish()
    }
    private func conflicts(_ a: RadioConnectionLease, _ b: RadioConnectionLease, inventory: PhysicalRadioInventory) -> Bool {
        if a.parentID == b.id || b.parentID == a.id { return false }
        if a.endpointID == b.endpointID { return true }
        if a.radioID != nil, a.radioID == b.radioID {
            return a.access == .exclusive || b.access == .exclusive || (a.access == .control && b.access == .control)
        }
        if a.driver == .kenwood, b.driver == .kenwood, a.ambiguousKenwoodInterface || b.ambiguousKenwoodInterface {
            let ra = inventory.radios.first { $0.id == a.radioID }, rb = inventory.radios.first { $0.id == b.radioID }
            return ra?.resolvedKenwood != true || rb?.resolvedKenwood != true
        }
        return false
    }
    func blocker(endpointID: String, driver: PhysicalRadioDriver, access: RadioLeaseAccess, ambiguousKenwoodInterface: Bool = false,
                 excluding: UUID? = nil) -> RadioConnectionLease? {
        lock.withLock {
            let candidate = RadioConnectionLease(id: UUID(), radioID: radio(for: endpointID)?.id, endpointID: endpointID,
                driver: driver, access: access, ambiguousKenwoodInterface: ambiguousKenwoodInterface)
            return reservations.values.first { $0.id != excluding && conflicts(candidate, $0, inventory: stored) }
        }
    }
    @discardableResult func acquire(id: UUID = UUID(), endpointID: String, driver: PhysicalRadioDriver,
        access: RadioLeaseAccess, ambiguousKenwoodInterface: Bool = false, parentID: UUID? = nil) throws -> UUID {
        let token = try lock.withLock {
            guard !storageProblem else { throw RadioRegistryError.inventory }
            if let existing = reservations[id] {
                guard existing.endpointID == endpointID, existing.driver == driver,
                    existing.access == access, existing.parentID == parentID,
                    existing.ambiguousKenwoodInterface == ambiguousKenwoodInterface else { throw RadioRegistryError.busy }; return id
            }
            if let parentID {
                guard let parent = reservations[parentID], !pendingRelease.contains(parentID), parent.parentID == nil,
                    parent.endpointID == endpointID, parent.driver == driver else { throw RadioRegistryError.busy }
            }
            if access == .control {
                guard driver == .ferrite, let parentID, let parent = reservations[parentID],
                    parent.access == .observation, parent.radioID != nil else { throw RadioRegistryError.busy }
            }
            let lease = RadioConnectionLease(id: id, radioID: radio(for: endpointID)?.id, endpointID: endpointID,
                driver: driver, access: access, ambiguousKenwoodInterface: ambiguousKenwoodInterface, parentID: parentID)
            guard !reservations.values.contains(where: { conflicts(lease, $0, inventory: stored) }) else { throw RadioRegistryError.busy }
            reservations[id] = lease
            return id
        }
        publish(); return token
    }
    /// A single mutating operation under an identified Ferrite observation.
    /// Other endpoints may keep observing, but no second control owner may write.
    func acquireFerriteControl(parentID: UUID, expectedRadioID: UUID) throws -> UUID {
        try lock.withLock {
            guard let parent = reservations[parentID], parent.radioID == expectedRadioID,
                parent.driver == .ferrite, parent.access == .observation else { throw RadioRegistryError.identity }
            return try acquire(endpointID: parent.endpointID, driver: .ferrite, access: .control, parentID: parentID)
        }
    }
    /// Routing needs the other endpoint closed and blocks new observers until
    /// readback (or confirmed transport closure) releases this child lease.
    func acquireFerriteRouting(parentID: UUID, expectedRadioID: UUID) throws -> UUID {
        try lock.withLock {
            guard let parent = reservations[parentID], parent.radioID == expectedRadioID,
                  parent.driver == .ferrite, parent.access == .observation else { throw RadioRegistryError.identity }
            return try acquire(endpointID: parent.endpointID, driver: .ferrite, access: .exclusive, parentID: parentID)
        }
    }
    func release(_ id: UUID?) {
        guard let id else { return }
        lock.withLock {
            if reservations.values.contains(where: { $0.parentID == id }) { pendingRelease.insert(id); return }
            let parent = reservations.removeValue(forKey: id)?.parentID
            pendingRelease.remove(id)
            if let parent, pendingRelease.contains(parent), !reservations.values.contains(where: { $0.parentID == parent }) {
                reservations.removeValue(forKey: parent); pendingRelease.remove(parent)
            }
        }
        publish()
    }
}
