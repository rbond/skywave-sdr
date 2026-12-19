import SwiftUI

@MainActor
struct APRSMessageView: View {
    @ObservedObject var inbox: APRSMessageInbox
    @Binding var callsign: String
    @Binding var path: String
    let source: APRSInputSource
    let settingsLocked: Bool
    let transmitBlocker: String?
    let send: APRSPacketSender?
    var connection: KenwoodPacketConnection? = nil
    var transmitRoute: APRSTransmitRoute? = nil
    var initialRecipient = ""
    var library: APRSMessageLibrary? = nil
    var conversationScope: APRSRadioConversationScope? = nil
    var sourceSettings: AnyView? = nil
    var authorizationID: String? = nil
    @State private var recipient = ""
    @State private var draft = ""
    @State private var conversation = ""
    @State private var sendError: String?
    @State private var review: APRSMacMessageReview?
    @FocusState private var focusMessage: Bool

    private var scope: APRSRadioConversationScope {
        conversationScope ?? .input(source, route: transmitRoute, kenwoodConnection: connection != nil)
    }
    private var currentContext: APRSMacMessageReviewContext {
        .init(sourceID: source.rawValue + "|" + scope.id, station: callsign, path: path,
              route: transmitRoute, connection: transmitRoute?.connection ?? connection?.id, authorizationID: authorizationID)
    }
    private var validation: String? {
        do {
            let packet = try APRSOutboundPacket.message(from: callsign, to: recipient, path: path, text: draft, identifier: "00001")
            guard packet.source.text != (try APRSAddress(recipient).text) else {
                return "Choose a recipient other than your own station callsign."
            }
            return nil
        } catch { return error.localizedDescription }
    }
    private var connectionProblem: String? {
        transmitBlocker ?? (send == nil ? "Connect the intended transmit-enabled KISS TNC first." : nil)
            ?? (currentContext.connection == nil ? "A current KISS connection is required to review a sending route." : nil)
    }

    var body: some View {
        APRSMessagesLayout(showsCompose: source.supportsTransmission) {
            Text(source.label).font(.subheadline.weight(.semibold))
            if let connection { APRSPacketConnectionView(connection: connection) }
            if source.supportsTransmission {
                APRSTransmitRouteView(route: transmitRoute)
                APRSStationFields(callsign: $callsign, path: $path, locked: settingsLocked)
                if let connectionProblem { Text(connectionProblem).font(.caption).foregroundStyle(.orange) }
                else { Text("KISS transmit enabled for this source. Review each message before sending.").font(.caption).foregroundStyle(.secondary) }
            } else {
                TextField("My callsign (optional inbox filter)", text: $callsign).disabled(settingsLocked)
                Text("Receive only. Received messages, bulletins and acknowledgements appear here; this input has no message, ACK or beacon sender.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } conversations: {
            APRSRadioConversationsView(records: inbox.records, readStatus: inbox.conversations,
                localCallsign: callsign, scope: scope, showsHeading: false, initialPeer: conversation,
                reply: source.supportsTransmission ? { peer in
                    invalidateReview(); recipient = peer; conversation = peer; focusMessage = true
                } : nil,
                cancel: source.supportsTransmission ? { inbox.cancel($0) } : nil)
        } compose: {
            APRSMessageComposerFields(recipient: $recipient, text: $draft, library: library,
                canReview: connectionProblem == nil && validation == nil,
                problem: connectionProblem ?? ((!recipient.isEmpty || !draft.isEmpty) ? validation : nil),
                focusMessage: $focusMessage, review: reviewMessage)
            if let sendError { Text(sendError).font(.caption).foregroundStyle(.orange) }
        } settings: {
            if let sourceSettings { sourceSettings }
            if source.supportsTransmission {
                Text("Up to four attempts, with the existing 30/60/120-second retry waits. Cancel further attempts in the conversation; an RF acknowledgement from the recipient establishes delivery.")
                    .font(.caption).foregroundStyle(.secondary)
                if !inbox.acknowledgementStatus.isEmpty { Text(inbox.acknowledgementStatus).font(.caption).foregroundStyle(.secondary) }
            }
            Button("Clear Message History", action: inbox.clearHistory).disabled(inbox.hasPending || inbox.records.isEmpty)
            if let error = inbox.storageError { Text(error).font(.caption).foregroundStyle(.orange) }
        }
        .onAppear { recipient = initialRecipient; conversation = initialRecipient }
        .onChange(of: initialRecipient) { _, value in invalidateReview(); recipient = value; conversation = value }
        .onChange(of: recipient) { _, value in invalidateReview(); conversation = value }
        .onChange(of: draft) { _, _ in invalidateReview() }
        .onChange(of: currentContext) { _, _ in invalidateReview() }
        .onChange(of: transmitBlocker) { _, _ in invalidateReview() }
        .onChange(of: send != nil) { _, _ in invalidateReview() }
        .onDisappear { invalidateReview(); review = nil }
        .sheet(item: $review) { frozen in
            APRSMessageReviewPage(station: frozen.context.station, recipient: frozen.recipient, text: frozen.text,
                routeSummary: frozen.context.route?.summary ?? source.label, path: frozen.context.path,
                packet: frozen.packetPreview,
                policy: "Single-use review, valid for 60 seconds. The message identifier is assigned on Send. The existing radio inbox retains its four-attempt retry policy; RF transmission and recipient reception are not confirmed by a host handoff.",
                problem: { frozen.problem(context: currentContext, recipient: recipient, text: draft, hasSender: send != nil, blocker: transmitBlocker) },
                send: { submit(frozen) }, cancel: { frozen.invalidate("Review cancelled."); review = nil },
                edit: { frozen.invalidate("Draft reopened; review again."); review = nil; focusMessage = true })
        }
    }
    private func invalidateReview() { review?.invalidate("The source, permissions or draft changed. Edit and review again.") }
    private func reviewMessage() {
        guard source.supportsTransmission, let send, connectionProblem == nil, validation == nil else { return }
        do {
            review = try APRSMacMessageReview(context: currentContext, recipient: recipient, text: draft, sender: send)
            sendError = nil; focusMessage = false
        } catch { sendError = error.localizedDescription }
    }
    private func submit(_ frozen: APRSMacMessageReview) {
        do {
            let message = try frozen.consume(context: currentContext, recipient: recipient, text: draft,
                hasSender: send != nil, blocker: transmitBlocker)
            review = nil
            try inbox.sendMessage(from: message.station, to: message.recipient, path: message.path,
                text: message.text, route: message.route, send: message.sender)
            draft = ""; sendError = nil
        } catch { review = nil; sendError = error.localizedDescription }
    }
}

struct APRSStationFields: View {
    @Binding var callsign: String
    @Binding var path: String
    let locked: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("My station callsign / SSID").font(.caption)
            TextField("My station callsign / SSID", text: $callsign)
            Text("Digipeater path").font(.caption)
            TextField("Digipeater path (blank for direct)", text: $path)
            Text("Example: WIDE2-1. Leave blank for direct RF.")
                .font(.caption2).foregroundStyle(.secondary)
            Text("The callsign and path are shared by messages, acknowledgements and beacons.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .disabled(locked)
    }
}

@MainActor
struct APRSBeaconView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var beacon: APRSBeaconTransmitter
    @Binding var callsign: String
    @Binding var path: String
    let settingsLocked: Bool
    let transmitBlocker: String?
    let send: APRSPacketSender?
    var connection: KenwoodPacketConnection? = nil
    var transmitRoute: APRSTransmitRoute? = nil
    var readRadioGPS: (() async -> KenwoodGPSFix?)? = nil
    var transmissionID: (@MainActor () -> UUID?)? = nil
    var positionSend: APRSPositionPacketSender? = nil
    var radioGPSStatus = ""
    var historyStore: APRSSentBeaconHistoryStore? = nil
    @AppStorage("aprsBeaconLatitude") private var latitude = ""
    @AppStorage("aprsBeaconLongitude") private var longitude = ""
    @AppStorage("aprsBeaconSymbol") private var symbol = "-"
    @AppStorage("aprsBeaconComment") private var comment = ""
    @AppStorage("aprsBeaconIntervalMinutes") private var intervalMinutes = 10
    @State private var startError: String?
    @State private var readingGPS = false
    @State private var copiedGPS: KenwoodGPSFix?
    @State private var gpsRead: Task<Void, Never>?

    private var packet: APRSOutboundPacket? { try? makePacket() }
    private var sendBlocker: String? {
        if beacon.navigation.armed { return "Stop movement beaconing before sending a separate beacon." }
        if let problem = beacon.navigation.positionProblem() { return problem }
        if !validation.isEmpty { return validation }
        return transmitBlocker ?? (send == nil ? "Connect a transmit-enabled KISS TNC first." : nil)
    }
    private func makePacket() throws -> APRSOutboundPacket {
        if beacon.navigation.source != .manual, let fix = beacon.navigation.fix {
            if let problem = beacon.navigation.positionProblem() { throw APRSOperationError.invalid(problem) }
            return try APRSOutboundPacket.beacon(from: callsign, path: path, latitude: fix.latitude, longitude: fix.longitude, symbol: symbol, comment: comment)
        }
        guard let lat = Double(latitude), let lon = Double(longitude) else {
            throw APRSOperationError.invalid("Enter latitude and longitude in decimal degrees. North/east are positive; south/west are negative.")
        }
        return try APRSOutboundPacket.beacon(from: callsign, path: path, latitude: lat, longitude: lon, symbol: symbol, comment: comment)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 12) {
                    if studio {
                        StudioSectionHeader(title: "Position Beacon", symbol: "location.circle")
                    } else { Text("Position Beacon").font(.headline) }
                    APRSTransmitRouteView(route: transmitRoute)
                    if let connection { APRSPacketConnectionView(connection: connection) }
                    Text("Enable APRS transmit in this radio’s APRS map connection controls.").font(.caption).foregroundStyle(.secondary)
                    APRSStationFields(callsign: $callsign, path: $path, locked: settingsLocked)
                    APRSBeaconNavigationView(navigation: beacon.navigation, latitude: $latitude, longitude: $longitude, review: reviewMovement)
                    if let readRadioGPS {
                        Button(readingGPS ? "Reading Radio GPS…" : "Use Radio GPS") {
                            gpsRead = Task {
                                readingGPS = true
                                defer { readingGPS = false }
                                if let fix = await readRadioGPS() {
                                    latitude = fix.latitudeText; longitude = fix.longitudeText
                                    copiedGPS = fix
                                    if let position = try? APRSPositionFix(source: .radio, provider: "kenwood-usb-snapshot",
                                        latitude: fix.latitude, longitude: fix.longitude, timestamp: fix.timestamp, receivedAt: .now) {
                                        beacon.navigation.importSnapshot(position)
                                    }
                                }
                            }
                        }
                        .disabled(readingGPS || beacon.isSending || beacon.isAutomatic)
                        Text("Reads a position once, briefly pausing Kenwood packet reception. It does not send a beacon or continuously track your location.")
                            .font(.caption).foregroundStyle(.secondary)
                        if !radioGPSStatus.isEmpty { Text(radioGPSStatus).font(.caption).foregroundStyle(.secondary) }
                        if let copiedGPS, latitude == copiedGPS.latitudeText, longitude == copiedGPS.longitudeText {
                            Text("GPS fix: \(copiedGPS.timestamp.formatted(date: .omitted, time: .standard)). Coordinates remain editable.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    APRSBeaconPositionFields(latitude: $latitude, longitude: $longitude, symbol: $symbol, comment: $comment)
                        .disabled(readingGPS)
                    APRSBeaconPacketPreview(packet: packet)
                    if case nil = packet {
                        Text(validation).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Send one report, use movement beaconing with a live source above, or repeat a manually entered fixed position below. Fixed schedules do not refresh GPS.")
                        .font(.caption).foregroundStyle(.secondary)
                    if send == nil {
                        Text("Choose Kenwood USB mode → KISS or Other USB KISS TNC, enable APRS transmit and start listening.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .padding(.trailing, 3)
                .disabled(beacon.isAutomatic || beacon.isSending)
                if let sendBlocker { Text(sendBlocker).font(.caption).foregroundStyle(.orange) }
                Button(beacon.isSending ? "Sending…" : "Review Beacon…", action: reviewBeacon)
                    .buttonStyle(.borderedProminent)
                    .disabled(sendBlocker != nil || beacon.isSending || beacon.isAutomatic || readingGPS)
                Text("A one-shot review sends one packet. Movement beaconing uses its own reviewed arm and live position source above. Automatic message acknowledgements have a separate opt-in in APRS Tools.")
                    .font(.caption).foregroundStyle(.secondary)
                fixedPositionRepeats.groupBoxStyle(StudioRadioSectionStyle(studio: studio))
                APRSSentBeaconHistoryButton(store: historyStore ?? beacon.sentBeaconHistory, currentCallsign: callsign)
                if let startError { Text(startError).font(.caption).foregroundStyle(.orange) }
                if !beacon.status.isEmpty { Text(beacon.status).font(.caption).foregroundStyle(.secondary) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 4)
        }
        .onDisappear { gpsRead?.cancel(); beacon.cancelReview(); if !beacon.navigation.armed { beacon.navigation.stop("Beacon editor closed; position tracking stopped.") } }
        .onChange(of: callsign) { _, _ in beacon.cancelReview(); beacon.navigation.disarm("Station changed; review movement again.") }
        .onChange(of: path) { _, _ in beacon.cancelReview(); beacon.navigation.disarm("Path changed; review movement again.") }
        .onChange(of: symbol) { _, _ in beacon.cancelReview(); beacon.navigation.disarm("Symbol changed; review movement again.") }
        .onChange(of: comment) { _, _ in beacon.cancelReview(); beacon.navigation.disarm("Comment changed; review movement again.") }
        .onChange(of: latitude) { _, _ in beacon.cancelReview() }
        .onChange(of: longitude) { _, _ in beacon.cancelReview() }
        .onChange(of: beacon.navigation.source) { _, _ in beacon.cancelReview() }
        .sheet(item: Binding(get: { beacon.preview }, set: { if $0 == nil { beacon.cancelReview() } })) { preview in
            MacAPRSBeaconReviewView(radioLabel: connection?.summary ?? "Kenwood · USB KISS",
                radioDetail: "Keep the handheld’s APRS frequency, modem and power correct. KISS does not continuously verify radio settings.",
                packet: preview.packet, position: preview.position, expiresAt: preview.expiresAt, deadline: preview.deadline,
                route: preview.route,
                canTransmit: { beacon.reviewCanTransmit && sendBlocker == nil },
                transmit: { beacon.transmitReviewed(preview.id, confirmed: $0) }, cancel: beacon.cancelReview)
        }
    }

    private var fixedPositionRepeats: some View {
        GroupBox("Fixed-position repeat beaconing · USB") {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Every")
                    TextField("Minutes", value: $intervalMinutes, format: .number)
                        .textFieldStyle(.roundedBorder).frame(width: 64)
                        .accessibilityLabel("Automatic beacon interval in minutes")
                    Text("min")
                    Stepper("Interval", value: $intervalMinutes, in: 1...1_440).labelsHidden()
                    Spacer(minLength: 0)
                }
                .disabled(beacon.isAutomatic || beacon.isSending)
                Button(beacon.isAutomatic ? "Stop Auto Beacon" : "Start Auto Beacon", action: toggleAutomatic)
                    .disabled(!beacon.isAutomatic && (sendBlocker != nil || beacon.isSending || readingGPS || intervalProblem != nil || beacon.navigation.source != .manual))
                    .help(beacon.isAutomatic ? "Stop future automatic beacons." : intervalProblem ?? sendBlocker ?? "Send now, then repeat at this interval.")
                if beacon.isAutomatic {
                    if let next = beacon.nextBeaconAt {
                        Text("Next: \(next.formatted(date: .omitted, time: .standard)) · \(beacon.sentCount) to TNC")
                            .font(.caption).monospacedDigit()
                    } else {
                        Text("Handing beacon to TNC…").font(.caption)
                    }
                } else {
                    Text(intervalProblem ?? "Sends now, then every \(intervalMinutes) min while Skywave and this KISS connection remain running.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var validation: String {
        do { _ = try makePacket(); return "" } catch { return error.localizedDescription }
    }

    private func reviewBeacon() {
        guard sendBlocker == nil, let send, let packet, let transmissionID else { return }
        startError = nil
        let fix = beacon.navigation.source == .manual ? nil : beacon.navigation.fix
        if let fix, let positionSend {
            beacon.reviewOnce(packet, position: fix, route: transmitRoute, connection: transmissionID, send: { _ in try await positionSend(packet,fix,120) })
        } else { beacon.reviewOnce(packet, position: fix, route: transmitRoute, connection: transmissionID, send: send) }
    }

    private func reviewMovement() {
        guard let send, let transmissionID else { startError = "Start a transmit-enabled KISS connection first."; return }
        let template = APRSBeaconTemplate(callsign: callsign, path: path, symbol: symbol, comment: comment, messaging: true)
        let reviewedCall = callsign, reviewedPath = path, reviewedSymbol = symbol, reviewedComment = comment
        beacon.reviewMovement(template: template, label: connection?.summary ?? "USB KISS", connection: {
            guard let id = transmissionID(), callsign == reviewedCall, path == reviewedPath, symbol == reviewedSymbol, comment == reviewedComment else { return nil }
            return id.uuidString
        }, send: send, positionSend: positionSend, route: transmitRoute)
    }

    private var intervalProblem: String? {
        (1...1_440).contains(intervalMinutes) ? nil : "Choose an interval from 1 to 1440 whole minutes."
    }

    private func toggleAutomatic() {
        if beacon.isAutomatic { beacon.stop(); return }
        guard sendBlocker == nil, let send, let packet else { return }
        do {
            try beacon.start(packet, every: intervalMinutes, route: transmitRoute, send: send)
            startError = nil
        } catch { startError = error.localizedDescription }
    }
}
