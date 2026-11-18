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
    @State private var recipient = ""
    @State private var draft = ""
    @State private var onlyMine = false
    @State private var sendError: String?

    private var shown: [APRSMessageRecord] {
        let local = (try? APRSAddress(callsign))?.text
        return inbox.records.filter { !onlyMine || $0.direction == .sent || $0.addressee == local || ["ALL", "CQ", "QST"].contains($0.addressee) }
    }

    private var validation: String? {
        do {
            _ = try APRSOutboundPacket.message(from: callsign, to: recipient, path: path, text: draft, identifier: "00001")
            return nil
        } catch { return error.localizedDescription }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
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
                TextField("My callsign (optional inbox filter)", text: $callsign).textFieldStyle(.roundedBorder)
            }
            List(shown) { record in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(record.source) → \(record.addressee)").font(.callout.bold())
                        Spacer()
                        Text(record.lastHeard, style: .time).font(.caption2)
                    }
                    Text(record.text).font(.callout).textSelection(.enabled).lineLimit(3)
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
                            Button("Reply") { recipient = record.source }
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
                        TextField("Recipient callsign / SSID", text: $recipient)
                        TextField("Message (up to 67 ASCII characters)", text: $draft, axis: .vertical)
                            .lineLimit(2...4)
                        DisclosureGroup(callsign.isEmpty ? "Configure my callsign and path" : "Station: \(callsign)") {
                            APRSStationFields(callsign: $callsign, path: $path, locked: settingsLocked)
                        }
                        Text(send == nil ? "Select KISS TNC, enable KISS transmit, then start listening to send."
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
    }

    private func sendMessage() {
        guard let send else { return }
        do {
            try inbox.sendMessage(from: callsign, to: recipient, path: path, text: draft, send: send)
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
    @Binding var callsign: String
    @Binding var path: String
    let settingsLocked: Bool
    let transmitBlocker: String?
    let send: APRSPacketSender?
    var readRadioGPS: (() async -> KenwoodGPSFix?)? = nil
    var radioGPSStatus = ""
    @AppStorage("aprsBeaconLatitude") private var latitude = ""
    @AppStorage("aprsBeaconLongitude") private var longitude = ""
    @AppStorage("aprsBeaconSymbol") private var symbol = "-"
    @AppStorage("aprsBeaconComment") private var comment = ""
    @State private var status = ""
    @State private var sending = false
    @State private var readingGPS = false
    @State private var copiedGPS: KenwoodGPSFix?
    @State private var transmission: Task<Void, Never>?

    private var packet: APRSOutboundPacket? { try? makePacket() }
    private var sendBlocker: String? {
        if !validation.isEmpty { return validation }
        return transmitBlocker ?? (send == nil ? "Connect a transmit-enabled KISS TNC first." : nil)
    }
    private func makePacket() throws -> APRSOutboundPacket {
        guard let lat = Double(latitude), let lon = Double(longitude) else {
            throw APRSOperationError.invalid("Enter latitude and longitude in decimal degrees. North/east are positive; south/west are negative.")
        }
        return try APRSOutboundPacket.beacon(from: callsign, path: path, latitude: lat, longitude: lon, symbol: symbol, comment: comment)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Manual Position Beacon").font(.headline)
                    Text("Requires KISS TNC with transmit enabled.").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    APRSStationFields(callsign: $callsign, path: $path, locked: settingsLocked)
                    if let readRadioGPS {
                        Button(readingGPS ? "Reading Radio GPS…" : "Use Radio GPS") {
                            transmission = Task {
                                readingGPS = true
                                defer { readingGPS = false }
                                if let fix = await readRadioGPS() {
                                    latitude = fix.latitudeText; longitude = fix.longitudeText
                                    copiedGPS = fix
                                }
                            }
                        }
                        .disabled(readingGPS || sending)
                        Text("Reads a position once, briefly pausing Kenwood packet reception. It does not send a beacon or continuously track your location.")
                            .font(.caption).foregroundStyle(.secondary)
                        if !radioGPSStatus.isEmpty { Text(radioGPSStatus).font(.caption).foregroundStyle(.secondary) }
                        if let copiedGPS, latitude == copiedGPS.latitudeText, longitude == copiedGPS.longitudeText {
                            Text("GPS fix: \(copiedGPS.timestamp.formatted(date: .omitted, time: .standard)). Coordinates remain editable.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text("Latitude (decimal degrees)").font(.caption)
                    TextField("Latitude (decimal degrees)", text: $latitude)
                        .disabled(readingGPS)
                    Text("Longitude (decimal degrees)").font(.caption)
                    TextField("Longitude (decimal degrees)", text: $longitude)
                        .disabled(readingGPS)
                    Text("North/east: positive · South/west: negative").font(.caption).foregroundStyle(.secondary)

                    Picker("Symbol", selection: $symbol) {
                        Text("Fixed station").tag("-")
                        Text("Vehicle").tag(">")
                        Text("Person").tag("[")
                    }
                    TextField("Comment (up to 43 ASCII characters)", text: $comment, axis: .vertical).lineLimit(2...3)
                    if let packet {
                        Text("Packet preview").font(.caption.bold())
                        Text(packet.tnc2).font(.caption.monospaced()).textSelection(.enabled)
                    } else {
                        Text(validation).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Each click sends one position report. There is no automatic beacon schedule. Enter coordinates manually or copy a current fix with Use Radio GPS on a connected TH-D74.")
                        .font(.caption).foregroundStyle(.secondary)
                    if send == nil {
                        Text("Select KISS TNC, enable KISS transmit, then start listening to send.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !status.isEmpty { Text(status).font(.callout).foregroundStyle(.secondary) }
                }
                .textFieldStyle(.roundedBorder)
                .padding(.trailing, 3)
            }
            Button(sending ? "Sending…" : "Send Beacon Once", action: sendBeacon)
                .buttonStyle(.borderedProminent).disabled(sendBlocker != nil || sending || readingGPS)
                .help(sendBlocker ?? "Send this position report once.")
            if let sendBlocker {
                Text(sendBlocker).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { transmission?.cancel() }
    }

    private var validation: String {
        do { _ = try makePacket(); return "" } catch { return error.localizedDescription }
    }

    private func sendBeacon() {
        guard !sending, let send, let packet else { return }
        sending = true
        transmission = Task {
            defer { sending = false; transmission = nil }
            do {
                try await send(packet.ax25)
                status = "Beacon handed to the TNC at \(Date.now.formatted(date: .omitted, time: .standard))."
            } catch { status = "Beacon not completed: \(error.localizedDescription)" }
        }
    }
}
