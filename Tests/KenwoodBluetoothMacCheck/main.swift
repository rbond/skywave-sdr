import AppKit
import SwiftUI
@testable import SkywaveSDR

private final class DeskRadio: ScanRadio, @unchecked Sendable {
    var devices = [RadioDevice(id: 0, name: "RTL-SDR QA", family: .rtlSDR)]
    var starts = 0
    func discover() {}
    func start(device: UInt32, frequency: UInt32) { starts += 1 }
    func stop() {}
    func tune(_ frequency: UInt32) {}
    func tune(_ frequency: UInt32, mode: ReceiverMode?) {}
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { 0 }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (94_900_000, .broadcastFM, 0, false) }
    func setMode(_ mode: ReceiverMode) {}
    func selectHDProgram(_ value: UInt32) {}
    func setScanMuted(_ value: Bool) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) {}
    func clearAudioTap() {}
    func snapshot() -> RadioSnapshot { RadioSnapshot(devices: devices, status: "QA · idle SDR", tunedFrequency: 94_900_000, mode: .broadcastFM) }
}

@_cdecl("bb_link_mac_check_main")
func bbLinkMacCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            var checks = 0
            func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
            let suite = "BBLinkMac.\(UUID())"
            let serviceSuite = suite + ".service", prefs = UserDefaults(suiteName: serviceSuite)!
            // UI storage is isolated with defaultAppStorage; the service has its own preferences.
            let uiPrefs = UserDefaults(suiteName: suite)!
            defer { uiPrefs.removePersistentDomain(forName: suite); prefs.removePersistentDomain(forName: serviceSuite) }
            uiPrefs.set(ReceiverDeskSource.kenwood.rawValue, forKey: "ReceiverDeskSource")
            uiPrefs.set(KenwoodDeskConnection.bluetooth.rawValue, forKey: "KenwoodDeskConnection")
            uiPrefs.set(APRSInputSource.kenwoodBluetooth.rawValue, forKey: "aprsInputSource")
            uiPrefs.set(APRSInputSource.kenwoodBluetooth.rawValue, forKey: MacAPRSWindowKind.kenwood.inputKey)
            uiPrefs.set("remembered-usb", forKey: "KenwoodDeskPort")
            uiPrefs.set("remembered-audio", forKey: "KenwoodDeskAudio")
            uiPrefs.set("remembered-packet-usb", forKey: "aprsSerialPortID")
            uiPrefs.set(false, forKey: "ReceiverDeskSignalControlsExpanded")
            uiPrefs.set(ReceiverDeskSource.kenwood.rawValue, forKey: "ReceiverSetupSource")
            uiPrefs.set("39.7", forKey: "KenwoodBluetoothBeaconLatitude")
            uiPrefs.set("-105.0", forKey: "KenwoodBluetoothBeaconLongitude")
            let ownership = KenwoodUseMonitor(preferences: prefs)
            let defaultService = MacKenwoodBluetoothAPRS(preferences: prefs, ownership: ownership, observesSleep: false)
            check(!defaultService.link.usesAdapterStatus && KenwoodDeskConnection.allCases == [.usb, .bluetooth],
                  "Mac defaults to native radio Bluetooth and offers no B.B. Link connection option")
            let radio = PacketRadio(); radio.usesAdapterStatus = false
            let link = BBLinkAPRSSession(transport: radio, preferences: prefs, startTimers: false, setupSettle: .zero, setupTimeout: .milliseconds(100))
            link.callsign = "N0CALL-1"
            let service = MacKenwoodBluetoothAPRS(link: link, preferences: prefs, ownership: ownership)
            let device = BBLinkDevice(id: radio.id, name: "TH-D74 QA")
            let fakeSDR = DeskRadio()
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BBLinkMac-\(UUID())")
            try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let session = RadioSession(radio: fakeSDR, preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
                transmissionFolder: folder.appendingPathComponent("clips"), kenwoodBluetoothAPRS: service)
            session.updateReceiverSelection(fakeSDR.devices)
            let desk = KenwoodDeskModel(discover: { [] }, audioDevices: { [] },
                connect: { _, _ in preconditionFailure("Desk opened USB for a Bluetooth display") },
                permission: { preconditionFailure("Bluetooth display requested microphone permission") })
            @MainActor func wait(_ predicate: () -> Bool) async {
                for _ in 0..<300 { if predicate() { return }; try? await Task.sleep(for: .milliseconds(10)) }
                preconditionFailure("Timed out waiting for shared direct Bluetooth state")
            }
            @MainActor func render<V: View>(_ view: V, name: String, width: CGFloat, height: CGFloat) async {
                let host = NSHostingView(rootView: view.defaultAppStorage(uiPrefs))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host
                window.alphaValue = 0; window.orderFront(nil)
                try? await Task.sleep(for: .milliseconds(350))
                // NavigationStack installs a native toolbar asynchronously. Normalize the
                // test window's content size after that installation, as for a user resize.
                window.setContentSize(NSSize(width: width, height: height)); host.layoutSubtreeIfNeeded()
                check(host.bounds.width == width && host.bounds.height == height, "\(name) grew from \(width)×\(height) to \(host.bounds.width)×\(host.bounds.height)")
                let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/kenwood-bluetooth-mac-check/\(name).png"))
                window.contentView = nil; window.close()
            }

            for (input, kenwoodPort, hint, name) in [
                (APRSInputSource.kiss, true, "kenwood", "grouped-source-usb-kiss"),
                (.kenwood, true, "kenwood", "grouped-source-usb-output"),
                (.kenwoodBluetooth, false, "kenwood", "grouped-source-bluetooth"),
                (.kiss, false, "otherKISS", "grouped-source-other-tnc")
            ] {
                uiPrefs.set(hint, forKey: MacAPRSSelection.kissRadioKey)
                await render(MacAPRSSourcePicker(input: .constant(input), isKenwoodPort: kenwoodPort).padding(12),
                    name: name, width: 780, height: 100)
            }
            uiPrefs.set("kenwood", forKey: MacAPRSSelection.kissRadioKey)
            service.scan()
            check(link.devices.count == 1, "Mac discovery uses the shared transport")
            ownership.requireDataModeAcknowledgement()
            let recoveryIssue = service.connectionIssue
            check(recoveryIssue?.contains("D-STAR") == true && !service.active,
                  "Stopped Bluetooth presents the actual persistent recovery blocker")
            service.connect(device, allowTransmit: false)
            check(!link.running && !service.active && service.connectionIssue == recoveryIssue && radio.commands.isEmpty,
                  "Recovery presentation preserves ownership interlock and opens no transport")
            await render(APRSMapView(session: session, window: .kenwood), name: "aprs-map-recovery-blocked", width: 1320, height: 940)
            await render(MacKenwoodBluetoothConnectionControls(service: service), name: "connection-recovery-compact", width: 320, height: 650)
            check(ownership.dataModeNeedsAcknowledgement && radio.commands.isEmpty && radio.dataPackets == 0,
                  "Viewing recovery never clears acknowledgement or probes/transmits on the radio")
            ownership.acknowledgeControlMode(); service.scan()
            check(service.connectionIssue == nil && !ownership.dataModeNeedsAcknowledgement && !link.running,
                  "Explicit recovery acknowledgement enables Connect without starting it")
            let usbID = UUID()
            check(ownership.begin(id: usbID, portID: "usb-qa", owner: .receiverDesk), "Reserve simulated USB receiver")
            service.connect(device, allowTransmit: false)
            check(!link.running && service.problem != nil && ownership.uses.count == 1, "USB owner blocks Bluetooth before any radio connection")
            ownership.end(usbID)
            service.connect(device, allowTransmit: false)
            await wait { session.kenwoodBluetoothActivity?.connected == true }
            let beforeShortcut = radio.commands.count
            session.selectKenwoodAPRSForDisplay(preferred: .kiss, preferences: prefs)
            check(prefs.string(forKey: "aprsInputSource") == APRSInputSource.kenwoodBluetooth.rawValue
                  && service.active && radio.commands.count == beforeShortcut && radio.dataPackets == 0,
                  "USB-flavored Desk/Setup shortcuts follow the active Bluetooth owner without connecting, reconfiguring or transmitting")
            let entry = KenwoodBluetoothBeaconInput(latitude: " 39.7\n", longitude: " −105.0 ", comment: "")
            check(entry.coordinates?.0 == 39.7 && entry.coordinates?.1 == -105 && entry.validationMessage == nil,
                  "Beacon coordinates accept surrounding whitespace and a pasted minus sign; comment is optional")
            check(entry.positionSummary?.contains("W") == true
                  && KenwoodBluetoothBeaconInput(latitude: "39.7", longitude: "105", comment: "").positionSummary?.contains("E") == true,
                  "Beacon form clearly displays the chosen east/west hemisphere")
            for bad in [
                KenwoodBluetoothBeaconInput(latitude: "", longitude: "-105", comment: ""),
                .init(latitude: "91", longitude: "-105", comment: ""),
                .init(latitude: "nan", longitude: "-105", comment: ""),
                .init(latitude: "39.7", longitude: "181", comment: ""),
                .init(latitude: "39.7", longitude: "-105", comment: String(repeating: "a", count: 44)),
                .init(latitude: "39.7", longitude: "-105", comment: "📻")
            ] { check(bad.validationMessage != nil, "Invalid beacon fields explain why Review is unavailable") }
            link.setBeaconAccess(true)
            check(entry.reviewBlocker(for: link)?.contains("Read Packet Settings") == true && radio.dataPackets == 0,
                  "Valid coordinates and transmit access still require verification on this native connection")
            await render(MacKenwoodBluetoothBeaconView(link: link), name: "beacon-needs-read", width: 320, height: 400)
            check(session.kenwoodBluetoothAPRS === service && session.kenwoodBluetoothAPRS.link === link, "Desk and APRS Map share the app-owned session")
            check(ownership.startBlocker(for: "different-usb-id") != nil && !ownership.begin(id: UUID(), portID: "other-usb", owner: .setup),
                  "Bluetooth reserves Kenwood controls across USB aliases")
            await link.packetSetup.read()
            check(!link.transmitEnabled && entry.reviewBlocker(for: link)?.contains("Enable APRS transmit") == true && radio.dataPackets == 0,
                  "Reading settings sends no RF and clearly requires transmit to be re-enabled afterward")
            link.setBeaconAccess(true)
            check(entry.reviewBlocker(for: link) == nil && radio.dataPackets == 0,
                  "Review becomes available after verification, transmit opt-in and valid coordinates")
            await render(MacKenwoodBluetoothBeaconView(link: link), name: "beacon-ready", width: 320, height: 400)
            uiPrefs.set("39.7", forKey: "aprsBeaconLatitude")
            uiPrefs.set("-105.0", forKey: "aprsBeaconLongitude")
            let usbBeacon = APRSBeaconTransmitter(), usbReviewConnection = UUID()
            await render(APRSBeaconView(beacon: usbBeacon, callsign: .constant("N0CALL-1"), path: .constant(""),
                settingsLocked: false, transmitBlocker: nil,
                send: { _ in preconditionFailure("Rendering the USB Beacon editor submitted RF") },
                transmissionID: { usbReviewConnection }), name: "beacon-usb", width: 320, height: 720)
            let reviewedPacket = try! APRSOutboundPacket.beacon(from: "N0CALL-1", path: "", latitude: 39.7, longitude: -105, symbol: ">", comment: "UI QA")
            await render(MacAPRSBeaconReviewView(radioLabel: "Kenwood · USB KISS", radioDetail: "Simulated review · no radio attached",
                packet: reviewedPacket, expiresAt: .now.addingTimeInterval(60), canTransmit: { true },
                transmit: { _ in preconditionFailure("Rendering the common review submitted RF") }, cancel: {}),
                name: "beacon-common-review", width: 568, height: 580)
            check(usbBeacon.preview == nil && !usbBeacon.isSending && !usbBeacon.isAutomatic,
                  "Opening the unified USB Beacon editor does not review, arm or transmit")
            link.setBeaconAccess(false)
            let packet = try! APRSOutboundPacket.beacon(from: "N0RX-7", path: "", latitude: 39.7, longitude: -105.0, symbol: "[", comment: "QA")
            radio.onEvent?(.bytes(KISSFrame.data(packet.ax25)))
            await wait { session.kenwoodBluetoothActivity?.packets == 1 }
            check(link.history.stations.count == 1 && session.kenwoodBluetoothActivity?.settings?.selected.frequency == 144_390_000,
                  "Shared station counts and verified tuning reach Receiver Desk")
            let commands = radio.commands.count
            for width in [1320.0, 1100.0] {
                await render(ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: desk, usesKenwood: true,
                    receiverSelector: AnyView(Text("Kenwood TH-D74"))), name: "desk-\(Int(width))", width: width, height: 940)
            }
            await render(RadioSetupGuideView(), name: "radio-setup-overview-compact", width: 390, height: 820)
            await render(RadioSetupRadioView(radio: .kenwood), name: "radio-setup-kenwood-compact", width: 390, height: 820)
            await render(RadioSetupRadioView(radio: .radtel), name: "radio-setup-radtel-compact", width: 390, height: 820)
            await render(RadioSetupRadioView(radio: .rtlSDR), name: "radio-setup-rtl-compact", width: 390, height: 820)
            await render(RadioSetupRadioView(radio: .sdrplay), name: "radio-setup-rsp-compact", width: 390, height: 820)
            await render(APRSMapView(session: session, window: .kenwood), name: "aprs-map", width: 1320, height: 940)
            await render(BBLinkPacketSetupView(session: link), name: "packet-setup", width: 620, height: 680)
            await render(APRSSetupSummaryView { link.packetSetupSummary }.padding(), name: "packet-setup-summary", width: 680, height: 640)
            for tool in APRSDirectTool.allCases {
                await render(APRSDirectToolsView(link: link, panel: tool), name: "tools-\(tool.rawValue.lowercased())", width: 680, height: 720)
            }
            let relay = session.remoteAPRSSnapshot()
            check(relay.valid && relay.connected && relay.origin == "kenwoodBluetooth" && relay.stations.count == 1 && relay.packets.count == 1,
                  "Native Bluetooth relay carries real stations and packets over the shared remote models")
            check(relay.packets[0].receivedVia?.kind == .kenwoodBluetooth && relay.stations[0].lastRFHeardAt != nil,
                  "Native Bluetooth input and RF freshness reach iPhone without inferring them from packet paths")
            check(relay.stations.first?.reception?.outer.source == "N0RX-7" && relay.packets.first?.reception?.outer.path.isEmpty == true,
                  "Native Bluetooth relays original header facts instead of inferring paths from truncated previews")
            let directRecord = APRSReceptionRecord(packet: link.history.recent[0], recent: link.history.recent)
            await render(APRSReceptionInspectorView(record: directRecord), name: "reception-direct", width: 680, height: 720)
            let relayed = APRSPacket(tnc2: "N0RX-7>APRS,N0DIG1,N0DIG2*,WIDE2-1:>Path QA")!
            let alternate = APRSPacket(tnc2: "N0RX-7>APRS:>Path QA", time: relayed.time.addingTimeInterval(-2))!
            await render(APRSReceptionInspectorView(record: .init(packet: relayed, recent: [relayed, alternate])), name: "reception-relayed", width: 680, height: 720)
            let gated = APRSPacket(tnc2: "IGATE>APRS:}N0ORIG>APRS,TCPIP,IGATE*:>Gateway QA")!
            await render(APRSReceptionInspectorView(record: .init(packet: gated, recent: [gated])), name: "reception-third-party", width: 680, height: 720)
            check(relay.revision < 0 && relay.service?.canStart == false && relay.service?.canStop == false
                  && relay.service?.transmitEnabled == false && relay.beaconBlocker != nil,
                  "Read-only relay never offers phone-side radio takeover or RF controls, including to older clients")
            check((try! SkywaveRemote.frame(.aprs(relay))).count <= SkywaveRemote.maximumFrameSize,
                  "Native relay is encodable within the production encrypted transport frame limit")
            let setupPeer = KenwoodBluetoothPeer(name: "TH-D74 QA", address: "01:02:03:04:05:06")!
            let setupHardware = KenwoodSetupHardware(serialDiscovery: { [] }, audioDiscovery: { [] }, bluetoothDiscovery: { [setupPeer] })
            let noPermissionHardware = KenwoodSetupHardware(serialDiscovery: { [] }, audioDiscovery: { [] },
                bluetoothDiscovery: { preconditionFailure("Diagnostics requested Bluetooth discovery without permission") })
            noPermissionHardware.refresh(includeBluetooth: false)
            check(noPermissionHardware.bluetooth.isEmpty, "Diagnostics skips permission-triggering Bluetooth discovery until access is granted")
            let setupModel = KenwoodSetupModel(discover: { [] }, connect: { _, _ in preconditionFailure("Receiver Setup opened USB while inspecting Bluetooth") })
            setupHardware.refresh()
            check(setupHardware.bluetooth == [setupPeer] && setupHardware.ports.isEmpty && setupHardware.audio.isEmpty,
                  "Receiver Setup identifies paired Bluetooth metadata without requiring USB audio/serial")
            await render(ReceiverSetupView(session: session, kenwoodHardware: setupHardware, kenwoodSetup: setupModel),
                name: "receiver-setup-connected", width: 790, height: 760)
            await render(MacRadioDiagnosticsView(session: session, hardware: setupHardware),
                name: "diagnostics-connected", width: 760, height: 720)
            let routing = MacDiagnosticsContext()
            routing.selectTarget("kenwood-bluetooth"); let firstRequest = routing.requestRevision
            routing.selectTarget("kenwood-bluetooth")
            check(routing.requestRevision != firstRequest && routing.preferredTargetID == "kenwood-bluetooth",
                  "Opening the same feature shortcut again reselects its connection after manual browsing")
            let diagnosticReport = RadioDiagnosticReport(snapshot: link.diagnosticSnapshot(), symptom: .overview,
                events: RadioDiagnosticEvents.shared.recent(for: .kenwoodBluetooth))
            check(diagnosticReport.checks.contains { $0.id == "audio" && $0.state == .unavailable },
                  "Diagnostics explains native Bluetooth audio limits without taking over the connection")
            await render(DiagnosticReportPreview(text: diagnosticReport.text()), name: "support-report-preview", width: 760, height: 720)
            check(link.running && radio.commands.count == commands && radio.dataPackets == 0 && fakeSDR.starts == 0 && !desk.busy,
                  "Opening/closing Desk, Map and Setup neither opens another connection nor sends RF or starts an SDR")
            check(uiPrefs.string(forKey: "KenwoodDeskPort") == "remembered-usb"
                  && uiPrefs.string(forKey: "KenwoodDeskAudio") == "remembered-audio"
                  && uiPrefs.string(forKey: "aprsSerialPortID") == "remembered-packet-usb"
                  && !uiPrefs.bool(forKey: "ReceiverDeskSignalControlsExpanded"),
                  "Bluetooth views preserve USB port/audio selections and Signal Controls layout preference")

            link.setBeaconAccess(true)
            link.review(latitude: 39.7, longitude: -105, symbol: "[", comment: "One reviewed beacon")
            check(link.preview != nil && radio.dataPackets == 0, "Mac beacon review sends nothing")
            let bluetoothReviewID = link.preview?.id
            let beforeLocalWindow = radio.commands.count
            uiPrefs.set(APRSInputSource.sdr.rawValue, forKey: MacAPRSWindowKind.local.inputKey)
            await render(APRSMapView(session: session, window: .local), name: "local-map-with-active-kenwood", width: 1320, height: 940)
            check(service.active && link.transmitEnabled && link.preview?.id == bluetoothReviewID
                  && radio.commands.count == beforeLocalWindow && radio.dataPackets == 0 && fakeSDR.starts == 0,
                  "Opening and closing Local APRS preserves the Kenwood Bluetooth review, transmit permission and connection without sending or starting an SDR")
            check(uiPrefs.string(forKey: MacAPRSWindowKind.local.inputKey) == APRSInputSource.sdr.rawValue
                  && uiPrefs.string(forKey: MacAPRSWindowKind.kenwood.inputKey) == APRSInputSource.kenwoodBluetooth.rawValue,
                  "Local APRS and Kenwood retain independent source selections while both views are used")
            link.transmit(); check(radio.dataPackets == 1, "Explicit confirmation submits one simulated beacon")
            radio.deferDisconnect = true
            service.stop()
            check(link.stopping && !ownership.uses.isEmpty && !ownership.begin(id: UUID(), portID: "usb-qa", owner: .receiverDesk),
                  "Ownership stays reserved until RFCOMM disconnect completes")
            radio.finishDisconnect()
            await wait { ownership.uses.isEmpty }
            check(!link.running && !link.stopping, "Completed disconnect releases the Kenwood")
            fakeSDR.devices = []
            await render(ReceiverSetupView(session: session, kenwoodHardware: setupHardware, kenwoodSetup: setupModel),
                name: "receiver-setup-paired", width: 790, height: 760)
            check(!link.running && !setupModel.isBusy && radio.dataPackets == 1,
                  "Opening Bluetooth-only Receiver Setup leaves a paired radio disconnected and sends no commands")
            fakeSDR.devices = [RadioDevice(id: 0, name: "RTL-SDR QA", family: .rtlSDR)]

            radio.deferDisconnect = false; radio.sources[1] = 1; radio.modes[1] = 4
            service.connect(device, allowTransmit: false)
            await wait { link.radioConnected }
            let preset = PacketRadioPreset(name: "Mac APRS", band: 1, frequency: 144_800_000, bitsPerSecond: 1200)
            await link.packetSetup.review(preset)
            let baseline = link.packetSetup.preview!.baseline
            radio.hook = { command in if command == "VM 1,0" { radio.hook = nil; service.stop() } }
            await link.packetSetup.applyReviewed()
            await wait { !service.active && ownership.uses.isEmpty }
            check(radio.sources[1] == 1 && radio.frequencies[1] == baseline.bands[1].vfoFrequency
                  && radio.modes[1] == baseline.bands[1].vfoMode && !link.packetSetup.needsManualRecovery,
                  "Mac Stop during setup waits for hidden VFO/source recovery before disconnect")
            service.connect(device, allowTransmit: false)
            await wait { link.radioConnected }
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
            await wait { !service.active && ownership.uses.isEmpty }
            check(!link.running && link.packetSettings == nil && radio.dataPackets == 1, "Mac sleep ends session and tuning without retries or RF")
            service.connect(device, allowTransmit: false)
            await wait { link.radioConnected }
            let quit = await ownership.prepareForTermination(timeout: .seconds(2))
            check(quit && !link.running && ownership.uses.isEmpty, "App quit stops shared direct Bluetooth and releases ownership")
            print("PASS: \(checks) Mac Bluetooth integration/layout assertions; shared session, USB exclusion, reviewed beacon, window close, setup recovery, sleep and quit. No physical radio/audio/RF.")
            finished = true
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
