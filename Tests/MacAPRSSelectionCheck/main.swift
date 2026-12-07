import Foundation

@main struct SelectionChecks {
    static func main() {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
        let suite = "MacAPRSSelectionQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        func reset() {
            prefs.removePersistentDomain(forName: suite)
            prefs.set("saved-usb", forKey: "aprsSerialPortID")
            prefs.set(19_200, forKey: "aprsSerialBaud")
            prefs.set("N0USB-1", forKey: "aprsStationCallsign")
            prefs.set("WIDE2-1", forKey: "aprsTransmitPath")
            prefs.set("N0BT-2", forKey: "bbLinkCallsign")
            prefs.set("", forKey: "bbLinkPath")
            prefs.set("USB", forKey: "KenwoodDeskConnection")
            prefs.set(true, forKey: "aprsAllowKISSTransmit")
        }
        for (input, expected) in [(APRSInputSource.sdr, MacAPRSRadioSource.sdr), (.kenwood, .kenwood), (.kenwoodBluetooth, .kenwood), (.radtel, .radtel)] {
            check(MacAPRSSelection.radioSource(input: input, kissRadio: nil, isKenwoodPort: nil) == expected, "Old source selections retain their radio group")
        }
        check(MacAPRSSelection.radioSource(input: .kiss, kissRadio: nil, isKenwoodPort: true) == .kenwood, "Old Kenwood USB KISS selection is recognized from metadata")
        check(MacAPRSSelection.radioSource(input: .kiss, kissRadio: nil, isKenwoodPort: false) == .otherKISS, "Old generic USB TNC selection is preserved")
        check(MacAPRSSelection.radioSource(input: .kiss, kissRadio: nil, isKenwoodPort: nil) == .otherKISS, "An unknown legacy TNC is not claimed as Kenwood")
        check(MacAPRSSelection.radioSource(input: .kiss, kissRadio: "kenwood", isKenwoodPort: nil) == .kenwood, "Saved Kenwood grouping survives an unplugged USB cable")
        check(MacAPRSSelection.radioSource(input: .kiss, kissRadio: "otherKISS", isKenwoodPort: nil) == .otherKISS, "Saved generic grouping survives an unplugged TNC")
        for mode in KenwoodAPRSUSBMode.allCases {
            check(MacAPRSSelection.input(connection: .usb, usbMode: mode) == mode.input, "USB mode retains its framing engine")
            check(MacAPRSSelection.input(connection: .bluetooth, usbMode: mode) == .kenwoodBluetooth, "Bluetooth always uses the native Bluetooth engine")
        }
        reset()
        check(MacAPRSSelection.openKenwood(preferred: .kenwoodBluetooth, activeUSB: nil, usbIsKenwood: false,
            bluetoothActive: false, preferences: prefs), "Desk can open the grouped Bluetooth page")
        check(prefs.string(forKey: "aprsInputSource") == "kenwoodBluetooth" && !prefs.bool(forKey: "aprsAllowKISSTransmit"), "Stopped transport switch keeps the legacy relay identifier and clears USB transmit consent")
        check(prefs.string(forKey: MacAPRSSelection.connectionKey) == "Bluetooth", "Grouped navigation remembers Bluetooth")
        check(prefs.string(forKey: "KenwoodDeskConnection") == "USB", "Opening APRS does not switch Receiver Desk audio/tuning")
        check(prefs.string(forKey: "aprsSerialPortID") == "saved-usb" && prefs.integer(forKey: "aprsSerialBaud") == 19_200, "Bluetooth navigation retains USB port/baud")
        check(prefs.string(forKey: "aprsStationCallsign") == "N0USB-1" && prefs.string(forKey: "bbLinkCallsign") == "N0BT-2"
            && prefs.string(forKey: "aprsTransmitPath") == "WIDE2-1" && prefs.string(forKey: "bbLinkPath") == "", "Transport grouping never merges or overwrites saved stations")
        reset(); prefs.set("radtelUSB", forKey: "aprsInputSource")
        MacAPRSSelection.openKenwood(preferred: .kenwoodBluetooth, activeUSB: .kiss, usbIsKenwood: true,
            bluetoothActive: false, preferences: prefs, preferredUSBPort: "different-usb")
        check(prefs.string(forKey: "aprsInputSource") == "kiss", "An active USB session wins over a Bluetooth shortcut")
        check(prefs.bool(forKey: "aprsAllowKISSTransmit") && prefs.string(forKey: "aprsSerialPortID") == "saved-usb", "Opening an active session preserves transmit consent and its selected endpoint")
        MacAPRSSelection.openKenwood(preferred: .kiss, activeUSB: .kenwood, usbIsKenwood: true, bluetoothActive: false, preferences: prefs)
        check(prefs.string(forKey: "aprsInputSource") == "kenwood", "Active receive-only APRS output stays text-framed")
        check(prefs.string(forKey: MacAPRSSelection.usbModeKey) == "output", "Text mode is remembered for later USB use")
        check(MacAPRSSelection.preferredUSBInput(preferences: prefs) == .kenwood, "Receiver Setup preserves the selected receive-only USB mode")
        MacAPRSSelection.rememberKenwood(.kenwoodBluetooth, preferences: prefs)
        prefs.set("kenwoodBluetooth", forKey: "aprsInputSource")
        check(MacAPRSSelection.preferredUSBInput(preferences: prefs) == .kenwood, "Returning from Bluetooth remembers USB text mode")
        reset()
        MacAPRSSelection.openKenwood(preferred: .kiss, activeUSB: nil, usbIsKenwood: false, bluetoothActive: true, preferences: prefs)
        check(prefs.string(forKey: "aprsInputSource") == "kenwoodBluetooth" && prefs.bool(forKey: "aprsAllowKISSTransmit"), "An active Bluetooth session wins over a USB shortcut without changing permissions")
        reset(); prefs.set("kiss", forKey: "aprsInputSource"); prefs.set("otherKISS", forKey: MacAPRSSelection.kissRadioKey)
        let before = prefs.persistentDomain(forName: suite)!
        check(!MacAPRSSelection.openKenwood(preferred: .kenwoodBluetooth, activeUSB: .kiss, usbIsKenwood: false,
            bluetoothActive: false, preferences: prefs), "A Kenwood shortcut cannot take over a generic USB TNC")
        check(NSDictionary(dictionary: before).isEqual(to: prefs.persistentDomain(forName: suite)!), "Generic-TNC refusal changes no settings")
        MacAPRSSelection.openKenwood(preferred: .kiss, activeUSB: nil, usbIsKenwood: false, bluetoothActive: false,
            preferences: prefs, preferredUSBPort: "inspected-kenwood")
        check(prefs.string(forKey: "aprsInputSource") == "kiss" && prefs.string(forKey: MacAPRSSelection.kissRadioKey) == "kenwood", "Receiver Setup can select Kenwood USB while retaining the phone's KISS identifier")
        check(!prefs.bool(forKey: "aprsAllowKISSTransmit"), "Changing generic KISS to Kenwood KISS requires fresh transmit consent even with the same framing identifier")
        check(prefs.string(forKey: "aprsSerialPortID") == "inspected-kenwood" && prefs.string(forKey: "aprsKenwoodSerialPortID") == "inspected-kenwood", "Receiver Setup opens the inspected USB port")
        check(prefs.integer(forKey: "aprsSerialBaud") == 19_200, "Selecting an inspected port does not invent a baud rate")
        reset()
        prefs.set(APRSInputSource.radtel.rawValue, forKey: "aprsInputSource")
        prefs.set(APRSInputSource.kenwoodBluetooth.rawValue, forKey: MacAPRSWindowKind.kenwood.inputKey)
        prefs.set(APRSInputSource.sdr.rawValue, forKey: MacAPRSWindowKind.local.inputKey)
        prefs.set("retained-radtel", forKey: "radtelAPRSRadioID")
        let windowBaseline = prefs.persistentDomain(forName: suite)!
        check(MacAPRSWindowKind.kenwood.initialInput(preferences: prefs) == .kenwoodBluetooth, "Opening Radtel cannot replace the Kenwood window's remembered transport")
        check(MacAPRSWindowKind.local.initialInput(preferences: prefs) == .sdr, "The SDR/TNC window retains its own source while a radio window is selected")
        check(NSDictionary(dictionary: windowBaseline).isEqual(to: prefs.persistentDomain(forName: suite)!), "Reading window restoration does not select a radio, alter permissions or write preferences")
        check(MacAPRSWindowKind.kenwood.portKey != MacAPRSWindowKind.local.portKey && MacAPRSWindowKind.kenwood.panelKey != MacAPRSWindowKind.local.panelKey, "Radio windows do not share endpoint or activity selection keys")
        MacAPRSSelection.openKenwood(preferred: .kiss, activeUSB: nil, usbIsKenwood: false, bluetoothActive: false, preferences: prefs)
        check(prefs.string(forKey: MacAPRSWindowKind.local.inputKey) == APRSInputSource.sdr.rawValue && prefs.string(forKey: "radtelAPRSRadioID") == "retained-radtel", "Opening Kenwood preserves local and Radtel window selections")
        check(prefs.string(forKey: MacAPRSWindowKind.kenwood.inputKey) == APRSInputSource.kiss.rawValue, "Kenwood navigation updates only its window transport plus legacy relay metadata")
        reset()
        prefs.set(APRSInputSource.kiss.rawValue, forKey: "aprsInputSource")
        prefs.set(MacAPRSRadioSource.kenwood.rawValue, forKey: MacAPRSSelection.kissRadioKey)
        check(MacAPRSWindowKind.local.initialInput(preferences: prefs) == .sdr, "Legacy Kenwood USB KISS is not restored into the generic TNC window")
        check(MacAPRSWindowKind.kenwood.initialInput(preferences: prefs) == .kiss, "Legacy Kenwood USB KISS restores in its dedicated radio window")
        check(MacAPRSWindowKind.kenwood.initialPort(preferences: prefs) == "saved-usb", "Legacy Kenwood USB endpoint is restored without replacing a disconnected saved choice")
        check(MacAPRSWindowKind.local.initialPort(preferences: prefs).isEmpty, "The generic TNC window never adopts a legacy Kenwood endpoint")
        print("PASS: \(checks) grouped Kenwood APRS selection/migration checks; preferences only, no radio or RF.")
    }
}
