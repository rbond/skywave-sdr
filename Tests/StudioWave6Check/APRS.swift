import SwiftUI
@testable import SkywaveSDR

@MainActor func checkPhoneAPRS() async throws {
    try await checkRadioReviews()
    try await checkStationDetails()
}

@MainActor private func checkRadioReviews() async throws {
    let radio = UUID(), context = UUID()
    let live = RemoteRadtelEndpoint(id: "fixture-usb", label: "USB Programming Cable · Port 1 — Detected",
                                    transport: .usb, blocker: nil)
    let saved = RemoteRadtelEndpoint(id: "fixture-saved", label: "USB Programming Cable · Port 2 — Saved",
                                     transport: .usb, blocker: "Cable is disconnected.", savedOnly: true)
    let model = RemoteAPRSModel()
    let station = "N0TEST-7", peer = "N0PEER-9", path = "WIDE1-1"
    func snapshot(revision: Int, control: RemoteRadtelControlState?, messages: [APRSMessageRecord] = []) -> RemoteAPRSState {
        let connected = control == nil
        let setup = APRSSetupSummary(callsign: station, path: path, transport: "Radtel USB", connected: connected,
                                     transmitAccess: connected ? "Reviewed messages enabled" : "Disconnected")
        return RemoteAPRSState(revision: revision, receiver: "Radtel RT-950 Pro", status: setup.transmitAccess,
            connected: connected, callsign: station, path: path, beaconBlocker: "Receive only", stations: [],
            packets: [], origin: "radtel", radtel: .init(context: context, radioID: radio,
                connectionID: connected ? UUID() : nil, setup: setup, messageBlocker: connected ? nil : "Disconnected",
                messages: messages, control: control))
    }
    for (index, detected) in [true, false].enumerated() {
        let control = RemoteRadtelControlState(running: false, canStop: false, endpoints: detected ? [live, saved] : [saved],
                                               preferredEndpointID: detected ? live.id : nil, transmitBlocker: nil)
        let state = snapshot(revision: index, control: control)
        guard state.valid, control.canStart == detected,
              control.visibleEndpoints(showSaved: false).map(\.id) == (detected ? [live.id] : []),
              !saved.selectable else { throw RadioError.message("Invalid phone connection fixture") }
        model.accept(state)
        let review = RemoteRadtelStartReview(context: context, receiver: state.receiver, control: control)
        try await capturePhone(RemoteRadtelStartView(model: model, review: review) { _ in
            preconditionFailure("A layout change tried to start KISS on the Mac")
        }, detected ? "aprs-radtel-start" : "aprs-radtel-unplugged")
        guard model.state?.radtel?.control == control, !model.serviceBusy else {
            throw RadioError.message("Phone presentation changed the saved Mac connection")
        }
    }

    let now = Date.now
    let via = APRSReceiveSource(kind: .radtelUSB, radioID: radio)
    let row = APRSMessageRecord(id: UUID(), time: now, lastHeard: now, source: peer, addressee: station,
        text: "Checking in at the trailhead", identifier: "013", kind: .text, direction: .received,
        delivery: .received, attempts: 0, copies: 1, receivedVia: via, detail: nil)
    let state = snapshot(revision: 2, control: nil, messages: [row])
    model.accept(state)
    let adapter = RemoteAPRSMessagesView(model: model,
        prepare: { _, _ in preconditionFailure("Unexpected message preparation") },
        send: { preconditionFailure("Unexpected message submission") },
        cancel: { _ in preconditionFailure("Unexpected cancellation of a retry") })
    let route = APRSTransmitRoute(via: via, callsign: station, path: path)
    let preview = RemoteRadtelMessagePreview(id: UUID(), token: UUID(), context: context, station: station,
        path: path, recipient: peer, text: "Copy, see you at the trailhead.", expiresAt: now.addingTimeInterval(60), route: route)
    model.beginMessage(preview.id)
    guard state.valid, preview.valid, model.acceptMessagePreview(preview), adapter.reviewProblem(preview) == nil else {
        throw RadioError.message("Invalid simulated Mac review")
    }
    try await capturePhone(APRSMessageReviewPage(station: station, recipient: peer, text: preview.text,
        routeSummary: route.summary, path: path, policy: adapter.reviewPolicy(preview), confirmation: .constant(false),
        problem: { adapter.reviewProblem(preview) }, send: { preconditionFailure("Unexpected confirmation") },
        cancel: { preconditionFailure("Unexpected review cancellation") }), "aprs-message-review")
    guard model.messagePreview?.token == preview.token, adapter.reviewProblem(preview) == nil else {
        throw RadioError.message("Phone presentation consumed the frozen message review")
    }
    model.cancelReview()
    try await capturePhone(adapter, "aprs-through-mac-messages")
    guard adapter.reviewProblem(preview) != nil, !model.messageBusy, model.state?.radtel?.messages.first?.id == row.id else {
        throw RadioError.message("Phone presentation changed the conversation or revived a cancelled review")
    }
}

@MainActor private func checkStationDetails() async throws {
    guard let packet = APRSPacket(tnc2: "N0PEER-7>APRS,N0DIGI*,WIDE2-1:!3945.00N/10500.00W>Mobile report", time: .now),
          let position = packet.position else { throw RadioError.message("Invalid sample position") }
    let rf = packet.received(on: .init(kind: .kenwoodUSB))
    let station = RemoteAPRSStation(id: rf.station, source: rf.source, heardAt: rf.time,
        latitude: position.latitude, longitude: position.longitude, positionAt: rf.time, detail: rf.body, weather: "",
        reception: .init(packet: rf), receivedVia: rf.receivedVia, lastRFHeardAt: rf.time,
        positionReceivedVia: rf.receivedVia, positionSymbol: "/>")
    let connection = RemoteAPRSPacketConnection(id: UUID(), band: 1, frequency: 144_390_000,
        bitsPerSecond: 1200, power: 2, verifiedAt: .now, kiss: true)
    guard station.valid, connection.valid else { throw RadioError.message("Invalid relayed station snapshot") }
    try await checkLiveAPRS(station, position: position)
    try await capturePhone(RemoteAPRSStationDetail(station: station).padding(), "aprs-mac-station", height: 510)
    try await capturePhone(RemoteAPRSPacketConnectionView(connection: connection).padding(),
                           "aprs-kenwood-band", height: 320)
    try await capturePhone(APRSReceptionInspectorView(record: .init(packet: rf, recent: [rf], isSample: true)),
                           "aprs-reception")

    // A retained status packet without coordinates avoids creating a live tile map.
    let suite = "PhoneAPRS-\(UUID())", preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let tools = APRSLocalToolsStore(origin: .aprsIS, inbox: APRSMessageInbox(historyURL: nil, preferences: preferences),
        preferences: preferences, observesLifecycle: false, notify: { _, _ in preconditionFailure("Unexpected notification") },
        requestNotifications: { preconditionFailure("Unexpected notification permission") })
    let watch = APRSISWatchlist(preferences: preferences, preferenceKey: "phone.watch",
        notify: { _ in preconditionFailure("Unexpected Internet alert") },
        requestPermission: { preconditionFailure("Unexpected Internet alert permission") })
    let session = APRSISSession(transportFactory: { preconditionFailure("Unexpected Internet connection") },
                                automaticMonitoring: false)
    let transmitter = APRSISTransmitController(session: session, preferences: preferences, namespace: suite,
        automaticPositionProvider: { preconditionFailure("Unexpected GPS access") }, automaticTimers: false, allowed: { false })
    guard let report = APRSPacket(tnc2: "N0BASE>APRS,TCPIP*,qAC,DEMO:>Field station listening", time: .now) else {
        throw RadioError.message("Invalid Internet report")
    }
    tools.beginSession()
    tools.receive(report.received(on: .init(kind: .aprsIS)))
    tools.endSession()
    try watch.add(report.source)
    guard let current = tools.history.stations[report.source], current.position == nil else {
        throw RadioError.message("Expected one retained station without a map")
    }
    try await capturePhone(PhoneAPRSISStationDetail(tools: tools, watchlist: watch, transmitter: transmitter, station: current),
                           "aprs-internet-station")
    try await capturePhone(APRSISWatchlistView(watchlist: watch), "aprs-internet-watchlist")
    guard !session.running, !transmitter.automatic.armed, !transmitter.automatic.tracking,
          !watch.settings.enabled, watch.contains(report.source), tools.history.recent.count == 1, !tools.isReceiving else {
        throw RadioError.message("Viewing phone APRS details changed the Internet service or retained history")
    }
}
