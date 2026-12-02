import AppKit
import Darwin
@testable import SkywaveSDR

@_cdecl("kenwood_remote_messages_check_main")
func kenwoodRemoteMessagesCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            var checks = 0
            @MainActor func check(_ value: @autoclosure () -> Bool, _ label: String) { checks += 1; precondition(value(), label) }
            @MainActor func refused(_ label: String, _ body: () throws -> Void) {
                do { try body(); preconditionFailure(label) } catch { checks += 1 }
            }
            @MainActor func wait(_ label: String, _ predicate: () -> Bool) async {
                let end = Date().addingTimeInterval(8)
                while !predicate() { precondition(Date() < end, label); try! await Task.sleep(for: .milliseconds(10)) }
            }
            let suite = "KenwoodRemoteMessages.\(UUID())", prefs = UserDefaults(suiteName: suite)!
            defer { prefs.removePersistentDomain(forName: suite) }
            prefs.set("N0TEST", forKey: "aprsStationCallsign"); prefs.set("", forKey: "aprsTransmitPath")
            let wire = TestKenwoodTransport(); wire.mode = 2; wire.allowPacketWrites = true
            let port = SerialPacketPort(id: "simulated-kenwood", name: "TH-D74 QA", path: "/no-physical-radio", isKenwood: true)
            let serial = APRSSerialInput(discover: { [port] }, connect: { _, _, _ in wire },
                verify: { _, _ in TestKenwoodTransport.packetSettings(mode: .kiss) })
            let usb = KenwoodRemoteAPRS(serial: serial, inbox: APRSMessageInbox(historyURL: nil, preferences: prefs), preferences: prefs)
            let radio = PacketRadio(); radio.usesAdapterStatus = false
            let link = BBLinkAPRSSession(transport: radio, preferences: prefs, startTimers: false, setupSettle: .zero, setupTimeout: .milliseconds(100))
            link.callsign = "N0TEST"; link.path = ""
            let bt = MacKenwoodBluetoothAPRS(link: link, preferences: prefs, ownership: KenwoodUseMonitor(preferences: prefs), observesSleep: false)
            let relay = KenwoodRemoteMessages(usb: usb, bluetooth: bt), owner = UUID(), other = UUID()
            relay.allows = { $0 == owner }
            @MainActor func snapshot() -> RemoteAPRSState {
                relay.snapshot(bt.relaySelected && !serial.isRunning ? bt.remoteSnapshot() : usb.snapshot())
            }
            @MainActor func draft(_ text: String = "Phone test") -> RemoteRadtelMessageDraft {
                .init(id: UUID(), context: snapshot().kenwoodMessages!.context, recipient: "N0PEER-7", text: text)
            }
            check(snapshot().valid && snapshot().kenwoodMessages?.messageBlocker != nil, "Stopped Kenwood has a bounded conversation snapshot and no transmit")
            refused("Stopped receive cannot prepare") { _ = try relay.prepare(draft(), owner: owner) }
            usb.start(portID: port.id, source: .kiss, baud: 9600, allowTransmit: true, acknowledge: false)
            await wait("USB connected") { serial.isConnected }
            check(snapshot().kenwoodMessages?.messageBlocker == nil, "Verified USB reuses transmit permission")
            refused("Wrong-model peer cannot prepare") { _ = try relay.prepare(draft(), owner: other) }
            let preview = try! relay.prepare(draft(), owner: owner)
            check(preview.valid && wire.packetWrites.isEmpty, "Review contains exact station/recipient and emits no packet")
            _ = relay.send(preview.token, owner: other)
            check(wire.packetWrites.isEmpty, "Other peer cannot consume review")
            _ = relay.send(preview.token, owner: owner)
            await wait("USB message submitted") { wire.lock.withLock { wire.packetWrites.count == 1 } }
            _ = relay.send(preview.token, owner: owner)
            check(wire.packetWrites.count == 1 && usb.inbox.records.first?.attempts == 1, "Review consumed once through existing USB inbox")
            let sent = usb.inbox.records.first!
            usb.receive(APRSPacket(tnc2: "N0OTHER>APRS::N0TEST   :ack\(sent.identifier!)")!, from: serial)
            check(usb.inbox.records.first { $0.id == sent.id }?.delivery == .waiting, "Wrong peer ACK cannot confirm")
            let ack = APRSPacket(tnc2: "N0PEER-7>APRS::N0TEST   :ack\(sent.identifier!)")!
            usb.receive(ack, from: serial)
            check(snapshot().kenwoodMessages!.messages.contains { $0.id == sent.id && $0.delivery == .acknowledged }, "Exact peer ACK relays delivery status")
            let incoming = APRSPacket(tnc2: "N0PEER-7>APRS::N0TEST   :Reply here{A1\r\n")!
            usb.receive(incoming, from: serial)
            check(snapshot().kenwoodMessages!.messages.contains { $0.direction == .received && $0.text == "Reply here" }, "Incoming CRLF conversation available for Reply")
            let stale = try! relay.prepare(draft("Stale station"), owner: owner)
            prefs.set("N0TEST-2", forKey: "aprsStationCallsign")
            _ = relay.send(stale.token, owner: owner)
            check(wire.packetWrites.count == 1, "Station change invalidates review")
            let pending = try! relay.prepare(draft("Cancel phone"), owner: owner)
            _ = relay.send(pending.token, owner: owner)
            await wait("Second queued") { usb.inbox.records.first?.attempts == 1 }
            let pendingID = usb.inbox.records.first!.id
            relay.forget(owner)
            check(usb.inbox.records.first { $0.id == pendingID }?.delivery == .cancelled && serial.isRunning, "Leaving cancels only phone work, leaves shared radio running")
            let own = try! usb.inbox.sendMessage(from: "N0TEST-2", to: "N0PEER-7", path: "", text: "Mac owned", send: usb.reviewedMessageSender())
            relay.forget(owner)
            check(usb.inbox.records.first { $0.id == own }?.delivery == .waiting, "Leaving does not cancel Mac-owned messages")
            relay.cancel(context: snapshot().kenwoodMessages!.context, id: own, owner: owner)
            check(usb.inbox.records.first { $0.id == own }?.delivery == .cancelled, "Explicit cancellation can stop a Mac-created waiting message")
            usb.setPaused(true)
            refused("Setup pause blocks messages") { _ = try relay.prepare(draft(), owner: owner) }
            usb.setPaused(false)
            usb.stop(); await serial.stopAndWait()

            bt.connect(.init(id: radio.id, name: "Kenwood QA"), allowTransmit: false)
            await wait("Bluetooth connected") { link.radioConnected }
            check(snapshot().origin == "kenwoodBluetooth" && snapshot().kenwoodMessages?.messageBlocker != nil, "Bluetooth receive-only conversation snapshot")
            await link.packetSetup.read(); link.setBeaconAccess(true)
            let btPreview = try! relay.prepare(draft("Bluetooth phone"), owner: owner)
            check(btPreview.station == "N0TEST" && radio.dataPackets == 0, "Bluetooth review sends no data or setup commands")
            _ = relay.send(btPreview.token, owner: owner)
            await wait("Bluetooth sent") { radio.dataPackets == 1 }
            check(link.inbox.records.first?.attempts == 1 && snapshot().kenwoodMessages!.guidance.contains("one attempt"), "Bluetooth uses its existing one-attempt engine")
            relay.forget(owner)
            check(link.inbox.records.first?.delivery == .cancelled && bt.active, "Bluetooth phone exit preserves app-owned connection")
            let background = try! relay.prepare(draft("Foreground check"), owner: owner)
            link.setForeground(false)
            _ = relay.send(background.token, owner: owner)
            check(radio.dataPackets == 1, "Mac Bluetooth foreground policy remains enforced")
            link.setForeground(true)
            let changed = try! relay.prepare(draft("Changed permission"), owner: owner)
            link.setBeaconAccess(false)
            _ = relay.send(changed.token, owner: owner)
            check(radio.dataPackets == 1, "Revoked Bluetooth permission invalidates review")
            let encoded = try! SkywaveRemote.frame(.aprs(snapshot()))
            check(encoded.count <= SkywaveRemote.maximumFrameSize && snapshot().valid, "Conversation snapshot stays valid within encrypted frame budget")
            bt.stop()
            print("PASS: \(checks) Kenwood Through Mac messaging checks; simulated USB/Bluetooth only, no physical radio or RF.")
            finished = true
        }
        while !finished { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
