import AppKit
@testable import SkywaveSDR

@MainActor func checkKenwoodHistory(sdr: any ScanRadio) async throws -> Int {
    var checks = 0
    func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
    let suite = "KenwoodHistoryQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let date = Date.now
    func packet(_ source: String, _ seconds: Double, _ body: String = "!4000.00N/07500.00W>saved") -> APRSPacket {
        APRSPacket(tnc2: "\(source)>APRS:\(body)", time: date.addingTimeInterval(seconds))!
    }
    func save(_ history: APRSStationHistory, count: Int, key: String) throws {
        prefs.set(try JSONEncoder().encode(APRSDirectArchive(version: 1, history: history, packetCount: count)), forKey: key)
    }
    var usbHistory = APRSStationHistory(), btHistory = APRSStationHistory()
    let common = packet("N0COMMON", -20), usbOnly = packet("N0USB", -10), btOnly = packet("N0BT", 0)
    usbHistory.receive(common); usbHistory.receive(usbOnly)
    btHistory.receive(common); btHistory.receive(btOnly)
    try save(usbHistory, count: 2, key: "localAPRS.usb.history")
    try save(btHistory, count: 2, key: "directAPRSHistory")
    let legacyData = prefs.data(forKey: "directAPRSHistory")
    let wire = TestKenwoodTransport(); wire.mode = 2
    let port = SerialPacketPort(id: "history-qa", name: "TH-D74 QA", path: "/no-physical-radio", isKenwood: true)
    let serial = APRSSerialInput(discover: { [port] }, connect: { _, _, _ in wire },
        verify: { _, _ in TestKenwoodTransport.packetSettings(mode: .kiss) })
    serial.refreshPorts()
    let usb = KenwoodRemoteAPRS(serial: serial, inbox: APRSMessageInbox(historyURL: nil, preferences: prefs), preferences: prefs)
    let radio = PacketRadio(); radio.usesAdapterStatus = false
    let link = BBLinkAPRSSession(transport: radio, preferences: prefs, startTimers: false, now: { date.addingTimeInterval(1) })
    let bluetooth = MacKenwoodBluetoothAPRS(link: link, preferences: prefs, ownership: KenwoodUseMonitor(preferences: prefs), observesSleep: false)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = RadioSession(radio: sdr, preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
        transmissionFolder: folder.appendingPathComponent("clips"), kenwoodBluetoothAPRS: bluetooth, kenwoodRemoteAPRS: usb)
    check(link.history.recent.map(\.id) == [btOnly.id, usbOnly.id, common.id] && usb.tools.packetCount == 3,
        "App merges USB and Bluetooth observations once, preserving IDs and newest-first order")
    check(link.history.stations.count == 3 && usb.tools.history.stations.count == 3 && link.packetCount == 3,
        "Kenwood APRS, USB KISS and Bluetooth use one in-memory saved archive")
    check(!usb.tools.isReceiving && usb.tools.sessionPacketCount == 0 && link.sessionPacketCount == 0 && !link.running,
        "Migration never fabricates live reception or starts a connection")
    check(session.sdrAPRSTools.history.recent.isEmpty && link.historyScopeDescription == usb.tools.historyScopeDescription,
        "SDR stays separate and Kenwood tools explain the shared clear scope")
    check(prefs.data(forKey: "directAPRSHistory") == legacyData, "Migration preserves the legacy archive backup")
    let restored = APRSSavedHistory(preferences: prefs, key: "localAPRS.usb.history")
    restored.mergeLegacyArchive(forKey: "directAPRSHistory")
    check(restored.packetCount == 3 && restored.history.recent.count == 3, "Relaunch does not import/count legacy observations again")
    usb.start(portID: port.id, source: .kiss, baud: 9600, allowTransmit: false, acknowledge: false)
    for _ in 0..<800 { if serial.isConnected { break }; try await Task.sleep(for: .milliseconds(5)) }
    check(serial.isConnected, "Simulated USB connection opens")
    let liveUSB = packet("N0LIVE", 1)
    usb.receive(liveUSB, from: serial)
    check(link.history.recent.first?.id == liveUSB.id && link.packetCount == 4 && usb.snapshot().stations.count == 1,
        "Live USB reaches shared Bluetooth history while the USB phone relay stays session-specific")
    link.clearSavedHistory()
    check(usb.tools.history.recent.isEmpty && usb.snapshot().stations.isEmpty && link.history.stations.isEmpty,
        "Clearing in Bluetooth also clears USB saved views and the current phone relay")
    check(serial.isConnected && usb.tools.sessionPacketCount == 1 && link.sessionPacketCount == 0,
        "Shared clear preserves each connection's health")
    usb.stop(); await serial.stopAndWait()
    link.connect(.init(id: radio.id, name: "Kenwood QA"), allowTransmit: false)
    let liveBT = try APRSOutboundPacket.beacon(from: "N0BTRX", path: "", latitude: 40, longitude: -75, symbol: ">", comment: "BT")
    radio.onEvent?(.bytes(KISSFrame.data(liveBT.ax25)))
    check(link.radioConnected && usb.tools.history.recent.first?.source == "N0BTRX" && usb.tools.packetCount == 1,
        "Live Bluetooth is saved into the USB archive without marking USB as receiving")
    check(!usb.tools.isReceiving && usb.tools.sessionPacketCount == 1 && link.sessionPacketCount == 1,
        "Bluetooth reception keeps its own live health counters")
    usb.tools.clearSavedHistory()
    check(link.history.stations.isEmpty && link.packetCount == 0 && link.radioConnected && link.sessionPacketCount == 1,
        "Clearing in USB clears Bluetooth views while reception continues")
    link.stop()
    let empty = APRSSavedHistory(preferences: prefs, key: "localAPRS.usb.history")
    empty.mergeLegacyArchive(forKey: "directAPRSHistory")
    check(empty.history.recent.isEmpty && empty.packetCount == 0, "Cleared observations cannot return from the legacy backup after relaunch")
    let phone = BBLinkAPRSSession(transport: PacketRadio(), preferences: prefs, startTimers: false)
    check(phone.packetCount == 2 && phone.history.stations.count == 2 && phone.historyScopeDescription == nil,
        "Unwired iPhone direct sessions retain the original independent archive behavior")
    // Exercise bounds, cached positions, trails and object removal during migration.
    var left = APRSStationHistory(), right = APRSStationHistory()
    for i in 0..<400 { left.receive(packet("S\(i)", Double(i))) }
    for i in 300..<700 { right.receive(packet("S\(i)", Double(i))) }
    left.merge(right)
    check(left.recent.count == 400 && left.stations.count == 500 && left.recent.first?.source == "S699" && left.stations["S0"] == nil && left.stations["S200"] != nil,
        "Merged archives keep the newest 400 packets and 500 stations")
    left = APRSStationHistory(); right = APRSStationHistory()
    for i in 0..<40 {
        let observation = packet("N0TRAIL", Double(i))
        if i < 20 { left.receive(observation) } else { right.receive(observation) }
    }
    left.merge(right)
    check(left.stations["N0TRAIL"]?.trail.count == 32 && left.stations["N0TRAIL"]?.positionAt == date.addingTimeInterval(39),
        "Migration combines position trails and retains the newest 32 samples")
    left = APRSStationHistory(); right = APRSStationHistory()
    left.receive(packet("N0OBJ", 0, ";OBJECT   *111111z4000.00N/07500.00W>live"))
    right.receive(packet("N0OBJ", 1, ";OBJECT   _111111z4000.00N/07500.00W>removed"))
    left.merge(right)
    check(left.stations.isEmpty && left.recent.count == 2, "An object removal in either archive prevents resurrection during merge")
    // An unreadable legacy archive remains untouched until the user clears history.
    prefs.removeObject(forKey: "localAPRS.usb.history.merged.directAPRSHistory")
    let broken = Data("unreadable".utf8)
    prefs.set(broken, forKey: "directAPRSHistory")
    let damaged = APRSSavedHistory(preferences: prefs, key: "localAPRS.usb.history")
    damaged.mergeLegacyArchive(forKey: "directAPRSHistory")
    damaged.receive(common); damaged.flush()
    check(damaged.storageError != nil && prefs.data(forKey: "directAPRSHistory") == broken,
        "A damaged legacy archive is preserved with a visible recovery notice")
    damaged.clear()
    let recovered = APRSSavedHistory(preferences: prefs, key: "localAPRS.usb.history")
    recovered.mergeLegacyArchive(forKey: "directAPRSHistory")
    check(recovered.storageError == nil && recovered.history.recent.isEmpty, "Explicit clear recovers migration without resurrecting old history")
    check(wire.packetWrites.isEmpty && radio.dataPackets == 0, "History migration, browsing and clearing transmit no packets")
    return checks
}
