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
    @State private var recipient = ""
    @State private var draft = ""
    @State private var onlyMine = false
    @State private var conversation = ""
    @State private var sendError: String?

    private var shown: [APRSMessageRecord] {
        let local = (try? APRSAddress(callsign))?.text
        let partner = (try? APRSAddress(conversation))?.text
        return inbox.records.filter {
            (!onlyMine || $0.direction == .sent || $0.addressee == local || ["ALL", "CQ", "QST"].contains($0.addressee))
                && (conversation.isEmpty || $0.source == partner || $0.addressee == partner)
        }
    }

    private var validation: String? {
        do {
            _ = try APRSOutboundPacket.message(from: callsign, to: recipient, path: path, text: draft, identifier: "00001")
            return nil
        } catch { return error.localizedDescription }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let connection { APRSPacketConnectionView(connection: connection) }
            Text("\(source.label) · \(source.supportsTransmission ? "APRS message inbox" : "receive-only message inbox")")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text("APRS Messages").font(.headline)
                Spacer()
                Button("Clear", action: inbox.clearHistory).disabled(inbox.hasPending || inbox.records.isEmpty)
            }
            Toggle("To my callsign and groups", isOn: $onlyMine)
                .font(.caption).disabled((try? APRSAddress(callsign)) == nil)
            if !source.supportsTransmission {
                TextField("My callsign (optional inbox filter)", text: $callsign).textFieldStyle(.roundedBorder).disabled(settingsLocked)
                APRSMessageAidsView(library: library ?? .shared, recipient: $conversation, text: .constant(""), mode: .filter)
            }
            if !conversation.isEmpty {
                HStack { Text("Conversation · \(conversation)").font(.caption); Spacer(); Button("Show All") { conversation = "" } }
            }
            List(shown) { record in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(record.source) → \(record.addressee)").font(.callout.bold())
                        Spacer()
                        Text(record.lastHeard, style: .time).font(.caption2)
                    }
                    Text(record.text).font(.callout).textSelection(.enabled).lineLimit(3)
                    if let route = record.transmitRoute { Text(route.summary).font(.caption2).foregroundStyle(.secondary) }
                    APRSMessageOriginView(record: record)
                    HStack {
                        Text(record.direction == .sent ? record.delivery.label : record.kind.rawValue.capitalized)
                        if record.direction == .sent { Text("\(record.attempts) attempts") }
                        if record.copies > 1 { Text("\(record.copies) copies") }
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                    if let detail = record.detail { Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
                    HStack {
                        if source.supportsTransmission, record.direction == .received, record.kind == .text,
                           (try? APRSAddress(record.source)) != nil {
                            Button("Reply") { recipient = record.source; conversation = record.source }
                        }
                        if record.delivery == .waiting { Button("Cancel retries") { inbox.cancel(record.id) } }
                    }
                    .font(.caption)
                }
                .padding(.vertical, 3)
            }
            .frame(minHeight: 100)
            .overlay {
                if shown.isEmpty { Text("Received messages appear here.").font(.callout).foregroundStyle(.secondary) }
            }
            if source.supportsTransmission {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Send and automatic acknowledgements: KISS TNC required")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        APRSTransmitRouteView(route: transmitRoute)
                        APRSMessageAidsView(library: library ?? .shared,
                            recipient: Binding(get: { recipient }, set: { recipient = $0; conversation = $0 }), text: $draft)
                        TextField("Recipient callsign / SSID", text: $recipient)
                        TextField("Message (up to 67 ASCII characters)", text: $draft, axis: .vertical)
                            .lineLimit(2...4)
                        DisclosureGroup(callsign.isEmpty ? "Configure my callsign and path" : "Station: \(callsign)") {
                            APRSStationFields(callsign: $callsign, path: $path, locked: settingsLocked)
                        }
                        Text(send == nil ? (source == .radtel ? "Enable APRS transmit in Radtel APRS Map’s connection controls to send messages." : "Choose Kenwood USB mode → KISS or Other USB KISS TNC, enable APRS transmit and start listening.")
                             : "Up to four attempts, with 30/60/120-second retry waits. Cancel retries from the message row.")
                            .font(.caption).foregroundStyle(.secondary)
                        if !recipient.isEmpty || !draft.isEmpty, let validation {
                            Text(validation).font(.caption).foregroundStyle(.secondary)
                        }
                        if let sendError { Text(sendError).font(.caption).foregroundStyle(.red) }
                        if !inbox.acknowledgementStatus.isEmpty {
                            Text(inbox.acknowledgementStatus).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .padding(.trailing, 3)
                }
                .frame(minHeight: 100, idealHeight: 230, maxHeight: 300)
                if let transmitBlocker {
                    Text(transmitBlocker).font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text("\(draft.utf8.count)/67").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Send Message", action: sendMessage)
                        .buttonStyle(.borderedProminent).disabled(send == nil || validation != nil)
                        .help(validation ?? (send == nil ? "Connect a transmit-enabled KISS TNC first." : "Send an APRS message through the TNC."))
                }
            } else {
                Text("Received messages, bulletins and acknowledgements appear here. This source cannot send messages or beacons.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = inbox.storageError { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .onAppear { recipient = initialRecipient; conversation = initialRecipient }
        .onChange(of: initialRecipient) { _, value in recipient = value; conversation = value }
    }

    private func sendMessage() {
        guard let send else { return }
        do {
            try inbox.sendMessage(from: callsign, to: recipient, path: path, text: draft, route: transmitRoute, send: send)
            draft = ""
            sendError = nil
        } catch { sendError = error.localizedDescription }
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
                    Text("Position Beacon").font(.headline)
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
                fixedPositionRepeats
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
        }, send: send, positionSend: positionSend)
    }

    private var intervalProblem: String? {
        (1...1_440).contains(intervalMinutes) ? nil : "Choose an interval from 1 to 1440 whole minutes."
    }

    private func toggleAutomatic() {
        if beacon.isAutomatic { beacon.stop(); return }
        guard sendBlocker == nil, let send, let packet else { return }
        do {
            try beacon.start(packet, every: intervalMinutes, send: send)
            startError = nil
        } catch { startError = error.localizedDescription }
    }
}
