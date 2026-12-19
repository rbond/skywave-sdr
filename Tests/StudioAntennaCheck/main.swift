import AppKit
import SwiftUI
@testable import SkywaveSDR

@MainActor private func inputPicker(in view: NSView) -> NSSegmentedControl? {
    if let picker = view as? NSSegmentedControl, picker.segmentCount == 2,
       picker.label(forSegment: 0) == "Antenna A", picker.label(forSegment: 1) == "Antenna B" {
        return picker
    }
    for child in view.subviews {
        if let picker = inputPicker(in: child) { return picker }
    }
    return nil
}

@MainActor private func checkVisibility(_ session: RadioSession, rsp: RadioDevice, rtl: RadioDevice) throws {
    let auto = ServiceReceiverChoice()
    let named = ServiceReceiverChoice(requestedID: rsp.id)
    let other = ServiceReceiverChoice(requestedID: rtl.id)
    let missing = ServiceReceiverChoice(requestedID: UInt32.max)
    guard named.showsSDRplayInput(in: session, assigned: nil, candidate: nil),
          !other.showsSDRplayInput(in: session, assigned: nil, candidate: nil, allowUnresolvedAuto: true),
          !missing.showsSDRplayInput(in: session, assigned: nil, candidate: rsp),
          auto.showsSDRplayInput(in: session, assigned: nil, candidate: rsp),
          !auto.showsSDRplayInput(in: session, assigned: nil, candidate: rtl, allowUnresolvedAuto: true),
          !auto.showsSDRplayInput(in: session, assigned: nil, candidate: nil),
          auto.showsSDRplayInput(in: session, assigned: nil, candidate: nil, allowUnresolvedAuto: true),
          other.showsSDRplayInput(in: session, assigned: rsp, candidate: rtl),
          !named.showsSDRplayInput(in: session, assigned: rtl, candidate: rsp) else {
        throw RadioError.message("Antenna visibility did not follow assignment, explicit choice, then Auto")
    }
}

@MainActor private func exercise(_ root: URL) async throws {
    let prefs = Fixtures.prefs
    defer {
        Fixtures.checkFrame = {}
        Fixtures.discoveryCount = { 0 }
        prefs.removePersistentDomain(forName: Fixtures.suite)
    }
    // Make Start Listening reflect receiver availability without probing for installed decoders.
    prefs.set("/usr/bin/false", forKey: "GPSSignalPocketSDRPath")
    prefs.set(GNSSLiveSource.sdr.rawValue, forKey: "gnssLiveSource")
    let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay RSP2pro · Simulated",
                          family: .sdrplay, identity: "antenna-rsp")
    let rtl = RadioDevice(id: 1, name: "RTL-SDR · Simulated", identity: "antenna-rtl")
    let devices = [rsp, rtl]

    for listening in devices {
        let desk = ToolRadio(devices), scanner = ToolRadio(devices)
        let serial = APRSSerialInput(discover: { [] }, connect: { _, _, _ in
            throw RadioError.message("Unexpected serial request")
        })
        let session = RadioSession(radio: desk, preferences: prefs,
            pinDatabaseURL: root.appendingPathComponent("\(listening.identity).sqlite"),
            transmissionFolder: root.appendingPathComponent("clips-\(listening.identity)"),
            backgroundRadio: scanner, kenwoodRemoteAPRS: KenwoodRemoteAPRS(serial: serial,
                inbox: APRSMessageInbox(historyURL: nil, preferences: prefs, preferenceKey: "antenna.usb"),
                preferences: prefs))
        session.updateReceiverSelection(devices)
        try checkVisibility(session, rsp: rsp, rtl: rtl)
        session.selectReceiver(listening.id)
        let antenna: ReceiverAntenna = listening == rsp ? .b : .a
        session.selectAntenna(antenna)
        session.listen(94_900_000, mode: .broadcastFM)
        let baseline = (desk.starts, desk.stops, desk.epoch, desk.commands, scanner.commands)
        Fixtures.discoveryCount = { desk.discoveries }
        let owner = "Simulated background service"

        @MainActor func check(_ name: String, requested: RadioDevice?, expected: RadioDevice?,
                              reserved: RadioDevice? = nil, activeInput: ReceiverAntenna? = nil,
                              width: CGFloat = 1050) async throws {
            let gps = GPSSignalReceiver(radtelGPS: RadtelGPS(hub: FerriteRadioHub(defaults: prefs), startsTimer: false))
            gps.loadExample()
            var expectedInput = activeInput ?? antenna
            Fixtures.checkFrame = {
                guard desk.running, desk.deviceID == listening.id, desk.frequency == 94_900_000,
                      desk.mode == .broadcastFM, session.selectedDevice == listening.id,
                      session.selectedAntenna == antenna, !scanner.running, !serial.isRunning,
                      (desk.starts, desk.stops, desk.epoch, desk.commands, scanner.commands) == baseline else {
                    throw RadioError.message("\(name) disturbed Desk playback, antenna or background radio")
                }
                let candidate = session.receiverForExternalReception("GNSS Lab", requestedID: requested?.id) {
                    GPSSignalReceiver.supports($0, in: session, constellation: gps.constellation)
                }
                guard candidate?.id == expected?.id, session.externalReceiver(for: owner)?.id == reserved?.id,
                      session.externalReceiver(for: "GNSS Lab") == (activeInput == nil ? nil : rsp) else {
                    throw RadioError.message("\(name) changed receiver availability or ownership")
                }
                let picker = NSApp.windows.compactMap { $0.contentView.flatMap(inputPicker(in:)) }.first
                if activeInput != nil || (requested ?? expected)?.family == .sdrplay {
                    guard let picker, picker.isEnabled == (activeInput == nil), !picker.isHiddenOrHasHiddenAncestor,
                          picker.visibleRect.width >= picker.bounds.width - 1, picker.visibleRect.height > 0,
                          picker.selectedSegment == (expectedInput == .b ? 1 : 0) else {
                        throw RadioError.message("\(name) lost or clipped its A/B control or selected the wrong port")
                    }
                    // Exercise the native action while another service owns the radio.
                    // The following layout switches must retain B without touching the Desk.
                    if reserved != nil, expectedInput == .a {
                        picker.selectedSegment = 1
                        guard picker.sendAction(picker.action, to: picker.target) else {
                            throw RadioError.message("Could not select Antenna B")
                        }
                        expectedInput = .b
                    }
                } else if picker != nil {
                    throw RadioError.message("\(name) showed SDRplay inputs for RTL-SDR")
                }
                guard !gps.busy, gps.source == .example, gps.fix != nil, gps.satellites.count == 7 else {
                    throw RadioError.message("\(name) lost the GPS example or started a live receiver")
                }
            }
            try await render(GPSSignalLabView(session: session, receiver: gps, discoverPorts: { [] },
                                              receiverChoice: ServiceReceiverChoice(requestedID: requested?.id)),
                             name, width: width, height: 1010, compare: true, rootWindow: true)
        }

        if listening == rsp {
            try await check("gnss-selected-sdrplay", requested: rsp, expected: rsp, width: 810)
            try await check("gnss-auto-rtl", requested: nil, expected: rtl)
            try await check("gnss-selected-rtl", requested: rtl, expected: rtl)
        } else {
            try await check("gnss-auto-sdrplay", requested: nil, expected: rsp, width: 810)
            guard await session.releaseForExternalReceiver(owner, receiverID: rsp.id) else {
                throw RadioError.message("Could not reserve the simulated SDRplay")
            }
            do {
                defer { session.restoreAfterExternalReceiver(owner) }
                try await check("gnss-busy-sdrplay", requested: rsp, expected: nil, reserved: rsp, width: 810)
            }
            try await check("gnss-released-sdrplay", requested: rsp, expected: rsp)
            guard await session.releaseForExternalReceiver("GNSS Lab", receiverID: rsp.id) else {
                throw RadioError.message("Could not simulate a GNSS assignment")
            }
            defer { session.restoreAfterExternalReceiver("GNSS Lab") }
            session.updateExternalReceiverActivity(.init(state: .receiving, frequencies: [1_575_420_000],
                detail: "Simulated reception", antenna: .b, biasT: false), for: "GNSS Lab")
            try await check("gnss-assigned-sdrplay", requested: nil, expected: nil, activeInput: .b, width: 810)
        }
    }
}

@_cdecl("studio_antenna_check_main")
func studioAntennaCheckMain() -> Int32 {
    runToolChecks(identifier: "com.skywave.check.studio-antenna", exercise: exercise)
}
