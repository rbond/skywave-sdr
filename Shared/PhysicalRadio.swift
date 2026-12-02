import Foundation

/// A physical radio's identity is separate from a cable, Bluetooth UUID, or a
/// transient SDR process identifier. Existing Kenwood/SDR preferences stay intact.
enum RadioEndpointKind: String, Codable, Sendable { case usbSerial, bluetoothLE, bluetoothClassic, bbLink, usbAudio, usbIQ }

enum PhysicalRadioDriver: String, Codable, Sendable {
    case ferrite = "radtel.rt950pro.ferrite", kenwood = "kenwood.thd74", rtlSDR = "sdr.rtl", sdrplay = "sdr.sdrplay"
}

enum RadioIdentityEvidence: String, Codable, Sendable { case reportedHardware, connectionIdentity, explicitAssociation }
enum RadioCapability: String, Codable, Sendable { case liveState, control, packets, gps, receiveAudio, iq }

struct RadioEndpoint: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let kind: RadioEndpointKind
    var label: String
    var identityKey: String? = nil
    var capabilities: [RadioCapability]? = nil
}

struct PhysicalRadio: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let driver: String
    var hardwareIdentity: String
    var name: String
    var firmware: String
    var endpoints: [RadioEndpoint]
    var preferredEndpointID: String?
    var evidence: RadioIdentityEvidence? = nil
    var identityAliases: [String]? = nil

    /// The first Ferrite inventory schema stored the reported MCU ID and its
    /// matching endpoint key, but omitted `evidence`. Preserve that historical
    /// proof when loading those records; names or adapter IDs cannot qualify.
    var hasFerriteHardwareIdentity: Bool {
        guard driver == PhysicalRadioDriver.ferrite.rawValue,
              evidence == nil || evidence == .reportedHardware else { return false }
        let bytes = Array(hardwareIdentity.utf8)
        return bytes.count == 24 && bytes.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            && bytes.contains { $0 != 48 } && bytes.contains { $0 != 102 }
            && endpoints.contains { $0.identityKey == hardwareIdentity }
    }

    var resolvedKenwood: Bool {
        driver == PhysicalRadioDriver.kenwood.rawValue && evidence == .explicitAssociation &&
        endpoints.contains { $0.kind == .usbSerial } && endpoints.contains { [.bluetoothClassic, .bbLink].contains($0.kind) }
    }
}

/// Versioned, local metadata only. Association requires a verified nonzero MCU
/// identity, never a model name, serial-adapter name or BLE advertisement.
struct PhysicalRadioInventory: Codable, Equatable, Sendable {
    var version = 1
    private(set) var radios: [PhysicalRadio] = []
    var valid: Bool {
        let endpoints = radios.flatMap(\.endpoints)
        return version == 1 && radios.count <= 128 && Set(radios.map(\.id)).count == radios.count &&
            Set(endpoints.map(\.id)).count == endpoints.count && endpoints.count <= 512 &&
            radios.allSatisfy { PhysicalRadioDriver(rawValue: $0.driver) != nil && !$0.hardwareIdentity.isEmpty && $0.hardwareIdentity.utf8.count <= 512 } &&
            endpoints.allSatisfy { !$0.id.isEmpty && $0.id.utf8.count <= 1024 }
    }

    mutating func register(endpoint: RadioEndpoint, driver: PhysicalRadioDriver, identity: String,
                           name: String, firmware: String = "", evidence: RadioIdentityEvidence) throws -> UUID {
        guard version == 1, !identity.isEmpty, identity.utf8.count <= 512, !endpoint.id.isEmpty else { throw RadioRegistryError.identity }
        let existing = radios.first { $0.driver == driver.rawValue && ($0.hardwareIdentity == identity || $0.identityAliases?.contains(identity) == true) }?.id
        guard existing != nil || radios.count < 128 else { throw RadioRegistryError.inventory }
        var endpoint = endpoint; endpoint.identityKey = identity
        // A cable can move to another radio. Its previous association is evidence
        // only until a new INFO reply identifies the unit now attached.
        for i in radios.indices {
            if radios[i].id != existing {
                radios[i].endpoints.removeAll { $0.id == endpoint.id }
                if radios[i].preferredEndpointID == endpoint.id { radios[i].preferredEndpointID = nil }
            }
        }
        if let i = radios.firstIndex(where: { $0.id == existing }) {
            if let e = radios[i].endpoints.firstIndex(where: { $0.id == endpoint.id }) { radios[i].endpoints[e] = endpoint }
            else { radios[i].endpoints.append(endpoint) }
            if !firmware.isEmpty { radios[i].firmware = firmware }
            // A new verified INFO read upgrades old Ferrite metadata without
            // replacing the stable radio UUID or any endpoint preferences.
            if driver == .ferrite, evidence == .reportedHardware { radios[i].evidence = .reportedHardware }
            return radios[i].id
        }
        let radio = PhysicalRadio(id: UUID(), driver: driver.rawValue, hardwareIdentity: identity,
            name: name, firmware: firmware, endpoints: [endpoint], preferredEndpointID: nil, evidence: evidence)
        radios.append(radio)
        return radio.id
    }

    /// Explicit user association is limited to Kenwood connection identities.
    /// Two independently reported hardware IDs are never silently merged.
    mutating func associateKenwood(_ first: UUID, _ second: UUID) throws {
        guard first != second,
              let a = radios.first(where: { $0.id == first }), let b = radios.first(where: { $0.id == second }),
              a.driver == PhysicalRadioDriver.kenwood.rawValue, b.driver == a.driver else { throw RadioRegistryError.identity }
        var merged = a
        let endpoints = a.endpoints + b.endpoints
        let bluetoothRadios = Set(endpoints.compactMap { $0.identityKey }.filter { $0.hasPrefix("kenwood-bt:") })
        let usbRadios = Set(endpoints.filter { $0.kind == .usbSerial }.compactMap(\.identityKey))
        guard bluetoothRadios.count <= 1, usbRadios.count <= 1 else { throw RadioRegistryError.identity }
        merged.endpoints += b.endpoints.filter { endpoint in !merged.endpoints.contains { $0.id == endpoint.id } }
        merged.identityAliases = Array(Set((a.identityAliases ?? []) + (b.identityAliases ?? []) + [a.hardwareIdentity, b.hardwareIdentity])).sorted()
        merged.evidence = .explicitAssociation
        radios.removeAll { $0.id == second }
        if let index = radios.firstIndex(where: { $0.id == first }) { radios[index] = merged }
    }

    var persistentCopy: Self {
        var copy = self
        // Ambiguous/missing SDR serials identify only this connection lifetime.
        // Do not accumulate an invented durable physical identity on each launch.
        copy.radios.removeAll { [PhysicalRadioDriver.rtlSDR, .sdrplay].map(\.rawValue).contains($0.driver) && $0.evidence == .connectionIdentity }
        return copy
    }

    mutating func separateKenwoodEndpoint(_ endpointID: String) throws {
        guard let i = radios.firstIndex(where: { $0.endpoints.contains { $0.id == endpointID } }),
              radios[i].driver == PhysicalRadioDriver.kenwood.rawValue, radios[i].endpoints.count > 1,
              let endpoint = radios[i].endpoints.first(where: { $0.id == endpointID }), let identity = endpoint.identityKey,
              radios.count < 128 else { throw RadioRegistryError.identity }
        radios[i].endpoints.removeAll { $0.id == endpointID }
        let remaining = radios[i].endpoints.compactMap(\.identityKey)
        radios[i].identityAliases = Array(Set(remaining)).sorted()
        if !remaining.contains(radios[i].hardwareIdentity), let key = remaining.first { radios[i].hardwareIdentity = key }
        if radios[i].preferredEndpointID == endpointID { radios[i].preferredEndpointID = nil }
        radios.append(.init(id: UUID(), driver: radios[i].driver, hardwareIdentity: identity, name: radios[i].name,
            firmware: radios[i].firmware, endpoints: [endpoint], preferredEndpointID: nil, evidence: .connectionIdentity))
    }

    mutating func prefer(_ endpointID: String, for radioID: UUID) {
        guard let i = radios.firstIndex(where: { $0.id == radioID }),
              radios[i].endpoints.contains(where: { $0.id == endpointID }) else { return }
        radios[i].preferredEndpointID = endpointID
    }
}
