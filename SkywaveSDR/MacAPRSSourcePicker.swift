import SwiftUI

struct MacAPRSSourcePicker: View {
    @Binding var input: APRSInputSource
    var isKenwoodPort: Bool?
    var disabled = false
    var activeUSB: APRSInputSource? = nil
    var activeUSBIsKenwood = false
    var bluetoothActive = false
    var didSelect: () -> Void = {}
    var sources: [MacAPRSRadioSource] = MacAPRSRadioSource.allCases
    @AppStorage(MacAPRSSelection.kissRadioKey) private var kissRadio = ""
    @AppStorage(MacAPRSSelection.connectionKey) private var rememberedConnection = KenwoodAPRSConnection.usb
    @AppStorage(MacAPRSSelection.usbModeKey) private var rememberedUSBMode = KenwoodAPRSUSBMode.kiss
    @AppStorage("aprsAllowKISSTransmit") private var allowUSBTransmit = false

    private var radio: MacAPRSRadioSource {
        if sources == [.kenwood] { return .kenwood }
        return MacAPRSSelection.radioSource(input: input, kissRadio: sources.contains(.kenwood) ? kissRadio : MacAPRSRadioSource.otherKISS.rawValue, isKenwoodPort: isKenwoodPort)
    }
    private var connection: KenwoodAPRSConnection { input == .kenwoodBluetooth ? .bluetooth : .usb }

    var body: some View {
        HStack(spacing: 14) {
            if sources.count > 1 {
                Picker("Source", selection: Binding(get: { radio }, set: selectRadio)) {
                    ForEach(sources) { Text($0.label).tag($0).disabled(sourceUnavailable($0)) }
                }.fixedSize()
            }
            if radio == .kenwood {
                Picker("Connection", selection: Binding(get: { connection }, set: selectConnection)) {
                    ForEach(KenwoodAPRSConnection.allCases) { Text($0.rawValue).tag($0) }
                }.fixedSize().disabled(activeUSB != nil || bluetoothActive)
                if connection == .usb {
                    Picker("USB mode", selection: Binding(get: { input == .kenwood ? KenwoodAPRSUSBMode.output : .kiss }, set: selectUSBMode)) {
                        ForEach(KenwoodAPRSUSBMode.allCases) { Text($0.label).tag($0) }
                    }.fixedSize().disabled(activeUSB != nil || bluetoothActive)
                }
            }
        }
        .disabled(disabled)
        .onAppear(perform: rememberCurrentSelection)
        .onChange(of: input) { _, _ in rememberCurrentSelection() }
        .onChange(of: isKenwoodPort) { _, _ in rememberCurrentSelection() }
    }

    private func selectRadio(_ value: MacAPRSRadioSource) {
        guard !disabled, !sourceUnavailable(value), value != radio else { return }
        switch value {
        case .sdr: input = .sdr
        case .radtel: input = .radtel
        case .otherKISS:
            kissRadio = value.rawValue; input = .kiss
        case .kenwood:
            guard activeUSB == nil || activeUSBIsKenwood else { return }
            kissRadio = value.rawValue
            input = activeUSB ?? (bluetoothActive ? .kenwoodBluetooth
                : MacAPRSSelection.input(connection: rememberedConnection, usbMode: rememberedUSBMode))
        }
        if activeUSB == nil, !bluetoothActive { allowUSBTransmit = false }
        didSelect()
    }

    private func sourceUnavailable(_ value: MacAPRSRadioSource) -> Bool {
        switch value {
        case .kenwood: activeUSB != nil && !activeUSBIsKenwood
        case .otherKISS: bluetoothActive || (activeUSB != nil && activeUSBIsKenwood)
        case .sdr, .radtel: false
        }
    }

    private func selectConnection(_ value: KenwoodAPRSConnection) {
        guard !disabled, activeUSB == nil, !bluetoothActive, value != connection else { return }
        kissRadio = MacAPRSRadioSource.kenwood.rawValue; rememberedConnection = value
        input = MacAPRSSelection.input(connection: value, usbMode: rememberedUSBMode)
        didSelect()
    }

    private func selectUSBMode(_ value: KenwoodAPRSUSBMode) {
        guard !disabled, activeUSB == nil, !bluetoothActive, input != value.input else { return }
        rememberedUSBMode = value; input = value.input
        didSelect()
    }

    private func rememberCurrentSelection() {
        switch input {
        case .kenwoodBluetooth: rememberedConnection = .bluetooth
        case .kenwood: rememberedConnection = .usb; rememberedUSBMode = .output
        case .kiss:
            if kissRadio.isEmpty, let isKenwoodPort {
                kissRadio = (isKenwoodPort ? MacAPRSRadioSource.kenwood : .otherKISS).rawValue
            }
            if radio == .kenwood { rememberedConnection = .usb; rememberedUSBMode = .kiss }
        case .sdr, .radtel: break
        }
    }
}

extension RadioSession {
    /// Desk/Setup shortcuts follow the active APRS owner without connecting or
    /// changing the Desk's audio/tuning connection choice.
    func selectKenwoodAPRSForDisplay(preferred: APRSInputSource, preferences: UserDefaults = .standard, preferredUSBPort: String? = nil) {
        let serial = kenwoodRemoteAPRS.serial
        MacAPRSSelection.openKenwood(preferred: preferred,
            activeUSB: serial.isRunning ? serial.activity?.source : nil,
            usbIsKenwood: serial.activity?.kenwoodPortID != nil,
            bluetoothActive: kenwoodBluetoothAPRS.active, preferences: preferences, preferredUSBPort: preferredUSBPort)
    }
}
