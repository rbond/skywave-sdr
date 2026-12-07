import Foundation

/// A window's presentation source is separate from the legacy relay default.
/// Opening either radio window never selects, stops or starts the other radio.
enum MacAPRSWindowKind: String {
    case local, kenwood

    var inputKey: String { self == .kenwood ? "aprsKenwoodWindowInput" : "aprsLocalWindowInput" }
    var portKey: String { self == .kenwood ? "aprsKenwoodSerialPortID" : "aprsOtherKISSSerialPortID" }
    var panelKey: String { "aprsWindowPanel.\(rawValue)" }
    var sources: [MacAPRSRadioSource] { self == .kenwood ? [.kenwood] : [.sdr, .otherKISS] }

    func initialInput(preferences: UserDefaults = .standard) -> APRSInputSource {
        if let saved = preferences.string(forKey: inputKey).flatMap(APRSInputSource.init(rawValue:)), accepts(saved) { return saved }
        let legacy = preferences.string(forKey: "aprsInputSource").flatMap(APRSInputSource.init(rawValue:))
        if let legacy, accepts(legacy),
           !(self == .local && legacy == .kiss && preferences.string(forKey: MacAPRSSelection.kissRadioKey) == MacAPRSRadioSource.kenwood.rawValue) { return legacy }
        if self == .kenwood {
            let connection = preferences.string(forKey: MacAPRSSelection.connectionKey).flatMap(KenwoodAPRSConnection.init(rawValue:)) ?? .usb
            let mode = preferences.string(forKey: MacAPRSSelection.usbModeKey).flatMap(KenwoodAPRSUSBMode.init(rawValue:)) ?? .kiss
            return MacAPRSSelection.input(connection: connection, usbMode: mode)
        }
        return .sdr
    }

    func accepts(_ input: APRSInputSource) -> Bool {
        self == .kenwood ? [.kenwood, .kiss, .kenwoodBluetooth].contains(input) : [.sdr, .kiss].contains(input)
    }

    func initialPort(preferences: UserDefaults = .standard) -> String {
        if let saved = preferences.string(forKey: portKey) { return saved }
        let legacyInput = preferences.string(forKey: "aprsInputSource").flatMap(APRSInputSource.init(rawValue:))
        let legacyIsKenwood = legacyInput == .kenwood || legacyInput == .kenwoodBluetooth
            || (legacyInput == .kiss && preferences.string(forKey: MacAPRSSelection.kissRadioKey) == MacAPRSRadioSource.kenwood.rawValue)
        guard (self == .kenwood && legacyIsKenwood) || (self == .local && legacyInput == .kiss && !legacyIsKenwood) else { return "" }
        return preferences.string(forKey: "aprsSerialPortID") ?? ""
    }
}

/// Mac navigation groups radio choices without changing packet framing, saved
/// engine identifiers, or the USB/Bluetooth origins sent to iPhone clients.
enum MacAPRSRadioSource: String, CaseIterable, Identifiable {
    case sdr, kenwood, otherKISS, radtel
    var id: Self { self }
    var label: String {
        switch self {
        case .sdr: "SDR receiver"
        case .kenwood: "Kenwood USB / Bluetooth"
        case .otherKISS: "Other USB KISS TNC"
        case .radtel: "Radtel USB / Bluetooth (KISS)"
        }
    }
}

enum KenwoodAPRSConnection: String, CaseIterable, Identifiable {
    case usb = "USB", bluetooth = "Bluetooth"
    var id: Self { self }
}

enum KenwoodAPRSUSBMode: String, CaseIterable, Identifiable {
    case kiss, output
    var id: Self { self }
    var label: String { self == .kiss ? "KISS" : "APRS output (receive only)" }
    var input: APRSInputSource { self == .kiss ? .kiss : .kenwood }
}

enum MacAPRSSelection {
    static let kissRadioKey = "aprsKISSRadioSource"
    static let connectionKey = "aprsKenwoodConnection"
    static let usbModeKey = "aprsKenwoodUSBMode"

    static func radioSource(input: APRSInputSource, kissRadio: String?, isKenwoodPort: Bool?) -> MacAPRSRadioSource {
        switch input {
        case .sdr: return .sdr
        case .kenwood, .kenwoodBluetooth: return .kenwood
        case .radtel: return .radtel
        case .kiss:
            if let saved = kissRadio.flatMap(MacAPRSRadioSource.init(rawValue:)), saved == .kenwood || saved == .otherKISS { return saved }
            // Old KISS selections may be a Kenwood or a generic TNC. Metadata
            // identifies connected ports; an unavailable port stays unclaimed.
            return isKenwoodPort == true ? .kenwood : .otherKISS
        }
    }

    static func input(connection: KenwoodAPRSConnection, usbMode: KenwoodAPRSUSBMode) -> APRSInputSource {
        connection == .bluetooth ? .kenwoodBluetooth : usbMode.input
    }

    static func preferredUSBInput(preferences: UserDefaults) -> APRSInputSource {
        if preferences.string(forKey: "aprsInputSource") == APRSInputSource.kenwood.rawValue { return .kenwood }
        return preferences.string(forKey: usbModeKey).flatMap(KenwoodAPRSUSBMode.init(rawValue:))?.input ?? .kiss
    }

    static func rememberKenwood(_ input: APRSInputSource, preferences: UserDefaults) {
        guard [.kiss, .kenwood, .kenwoodBluetooth].contains(input) else { return }
        preferences.set(MacAPRSRadioSource.kenwood.rawValue, forKey: kissRadioKey)
        preferences.set((input == .kenwoodBluetooth ? KenwoodAPRSConnection.bluetooth : .usb).rawValue, forKey: connectionKey)
        if input != .kenwoodBluetooth {
            preferences.set((input == .kenwood ? KenwoodAPRSUSBMode.output : .kiss).rawValue, forKey: usbModeKey)
        }
    }

    /// Opening a feature selects its page only. An already-running Kenwood
    /// engine wins over a shortcut's requested transport; generic TNCs stay put.
    @discardableResult static func openKenwood(preferred: APRSInputSource, activeUSB: APRSInputSource?,
        usbIsKenwood: Bool, bluetoothActive: Bool, preferences: UserDefaults, preferredUSBPort: String? = nil) -> Bool {
        if activeUSB != nil && !usbIsKenwood { return false }
        let input = activeUSB ?? (bluetoothActive ? .kenwoodBluetooth : preferred)
        guard [.kiss, .kenwood, .kenwoodBluetooth].contains(input) else { return false }
        let previousInput = preferences.string(forKey: "aprsInputSource")
        let changingKISSRadio = input == .kiss && preferences.string(forKey: kissRadioKey) != MacAPRSRadioSource.kenwood.rawValue
        let changingPort = preferredUSBPort.map { !$0.isEmpty && $0 != preferences.string(forKey: "aprsSerialPortID") } ?? false
        if activeUSB == nil, !bluetoothActive, previousInput != input.rawValue || changingKISSRadio || changingPort {
            preferences.set(false, forKey: "aprsAllowKISSTransmit")
        }
        rememberKenwood(input, preferences: preferences)
        if activeUSB == nil, !bluetoothActive, input != .kenwoodBluetooth, let port = preferredUSBPort, !port.isEmpty {
            preferences.set(port, forKey: "aprsSerialPortID")
            preferences.set(port, forKey: "aprsKenwoodSerialPortID")
        }
        preferences.set(input.rawValue, forKey: "aprsInputSource")
        preferences.set(input.rawValue, forKey: MacAPRSWindowKind.kenwood.inputKey)
        return true
    }
}
