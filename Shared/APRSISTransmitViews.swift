import CoreLocation
import SwiftUI

struct APRSISMessageComposeRequest: Identifiable {
    let id = UUID()
    var recipient = ""
}

/// The same Beacon destination used by the radio screens, with an explicit
/// Internet route and the existing reviewed, single-use sender.
@MainActor struct APRSISBeaconPanel: View {
    @ObservedObject var transmitter: APRSISTransmitController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("APRS-IS Beacon", systemImage: "location.circle").font(.headline)
            Text(transmitter.stationSummary).font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Text("Choose a position, symbol and comment, then review before publishing. Each confirmation sends one beacon via APRS-IS.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            APRSISBeaconButton(transmitter: transmitter)
            if let problem = transmitter.transmitProblem {
                Text(problem).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let submitted = transmitter.lastBeaconSubmittedAt {
                Text("Last submitted: \(submitted.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Direct Internet controls never acquire a radio writer or a feed-area center.
@MainActor struct APRSISBeaconButton: View {
    @ObservedObject var transmitter: APRSISTransmitController
    @State private var showing = false
    var body: some View {
        Button("Beacon Now", systemImage: "location.circle") { showing = true }
            .buttonStyle(.bordered).controlSize(.large).labelStyle(.titleAndIcon)
            .disabled(!transmitter.ready)
            .help(transmitter.transmitProblem ?? "Review one position beacon sent via APRS-IS")
            .sheet(isPresented: $showing) { APRSISBeaconEditorView(transmitter: transmitter) }
    }
}

@MainActor struct APRSISBeaconEditorView: View {
    @ObservedObject var transmitter: APRSISTransmitController
    @StateObject private var location = APRSObserverLocation()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage private var latitude: String
    @AppStorage private var longitude: String
    @AppStorage private var symbol: String
    @AppStorage private var comment: String
    @State private var deviceFix: APRSPositionFix?
    @State private var requestedLocation = false
    @State private var review: APRSISTransmitController.BeaconReview?
    @State private var issue: String?
    @State private var sending = false
    @State private var submitted = false
    @State private var submissionTask: Task<Void, Never>?

    init(transmitter: APRSISTransmitController) {
        self.transmitter = transmitter
        let preferences = transmitter.beaconDraftPreferences
        let prefix = transmitter.beaconDraftPreferencePrefix
        _latitude = AppStorage(wrappedValue: "", prefix + "latitude", store: preferences)
        _longitude = AppStorage(wrappedValue: "", prefix + "longitude", store: preferences)
        _symbol = AppStorage(wrappedValue: "/>", prefix + "symbol", store: preferences)
        _comment = AppStorage(wrappedValue: "", prefix + "comment", store: preferences)
    }

    var body: some View {
        NavigationStack {
            Form {
                if submitted {
                    Section {
                        Label("Beacon submitted to APRS-IS", systemImage: "checkmark.circle")
                            .foregroundStyle(.green)
                        Text("One position beacon was submitted. This does not confirm reception by another station.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Prepare Another Beacon") { submitted = false; issue = nil }
                    }
                } else if let review {
                    beaconReview(review)
                } else {
                    positionFields
                    Section("Symbol & comment") {
                        APRSISTransmitSymbolButton(symbol: $symbol)
                        TextField("Comment (optional)", text: $comment, axis: .vertical).lineLimit(2...4)
                        Text("\(comment.utf8.count)/43 ASCII characters")
                            .font(.caption).foregroundStyle(comment.utf8.count > 43 ? Color.orange : .secondary)
                    }
                    Section {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            VStack(alignment: .leading, spacing: 10) {
                                Button("Review Beacon", systemImage: "doc.text.magnifyingglass", action: prepare)
                                    .buttonStyle(.borderedProminent).controlSize(.large).labelStyle(.titleAndIcon)
                                    .disabled(transmitter.beaconProblem != nil || location.locating || sending)
                                if let problem = transmitter.beaconProblem { Text(problem).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
                if let issue { Section { Text(issue).font(.callout).foregroundStyle(.orange) } }
                if sending { Section { ProgressView("Submitting one beacon…") } }
            }
            .formStyle(.grouped)
            .disabled(sending)
            .navigationTitle("APRS-IS Beacon")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(submitted ? "Done" : "Cancel") {
                        submissionTask?.cancel(); cancelLocation(); dismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 500, idealWidth: 560, minHeight: 600, idealHeight: 720)
        #endif
        .onChange(of: location.fix?.timestamp) { _, _ in receiveLocation() }
        .onChange(of: latitude) { _, value in
            if let deviceFix, value != deviceFix.latitudeText { self.deviceFix = nil }
            invalidateReviewForDraftChange()
        }
        .onChange(of: longitude) { _, value in
            if let deviceFix, value != deviceFix.longitudeText { self.deviceFix = nil }
            invalidateReviewForDraftChange()
        }
        .onChange(of: symbol) { _, _ in invalidateReviewForDraftChange() }
        .onChange(of: comment) { _, _ in invalidateReviewForDraftChange() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { endPresentation() }
        }
        .onDisappear { endPresentation() }
    }

    private var positionFields: some View {
        Section {
            Text("\(transmitter.stationSummary)").font(.subheadline.weight(.semibold))
            TextField("Latitude (decimal degrees)", text: $latitude)
                #if os(iOS)
                .keyboardType(.numbersAndPunctuation)
                #endif
                .disabled(location.locating)
                .accessibilityLabel("Beacon latitude in decimal degrees")
            TextField("Longitude (decimal degrees)", text: $longitude)
                #if os(iOS)
                .keyboardType(.numbersAndPunctuation)
                #endif
                .disabled(location.locating)
                .accessibilityLabel("Beacon longitude in decimal degrees")
            Button("Use Current Location", systemImage: "location") {
                requestedLocation = true; location.request(clearPreviousFix: true)
            }.disabled(location.locating)
            if location.locating {
                ProgressView("Requesting this device’s location…")
                Button("Cancel Location Request", action: cancelLocation)
            }
            if requestedLocation || deviceFix != nil { Text(location.status).font(.caption).foregroundStyle(.secondary) }
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                Text(deviceFix?.summary(at: timeline.date) ?? "Manual coordinates · GPS freshness and accuracy are not known")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: { Text("Beacon position") }
        footer: {
            Text("Coordinates, symbol and comment are remembered on this device. Saved coordinates reopen as manual entry; request Current Location for a fresh fix. The receive area and map center do not set your beacon position.")
        }
    }

    private func beaconReview(_ review: APRSISTransmitController.BeaconReview) -> some View {
        Group {
            Section("Review public position") {
                Label("Send via APRS-IS · \(review.context.callsign)", systemImage: "globe.americas")
                    .font(.headline)
                Text("\(review.position.latitudeText), \(review.position.longitudeText)")
                    .font(.body.monospaced()).textSelection(.enabled)
                APRSISTransmitSymbolSummary(symbol: review.symbol)
                if !review.comment.isEmpty { Text(review.comment).textSelection(.enabled) }
                Text("This position, callsign and comment will be public on the APRS network.")
                    .font(.callout)
                Text(review.packet.tnc2).font(.caption.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let problem = transmitter.reviewProblem(review)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(review.position.summary(at: timeline.date)).font(.caption).foregroundStyle(.secondary)
                        Text(problem ?? "Single-use review · expires at \(review.expiresAt.formatted(date: .omitted, time: .standard))")
                            .font(.caption).foregroundStyle(problem == nil ? Color.secondary : .orange)
                        Button("Send Beacon Once", systemImage: "paperplane") { submit(review) }
                            .buttonStyle(.borderedProminent).labelStyle(.titleAndIcon)
                            .disabled(problem != nil || sending)
                    }
                }
                Button("Edit & Review Again") { transmitter.cancelReview(review); self.review = nil; issue = nil }
            }
        }
    }

    private func prepare() {
        do {
            let position: APRSPositionFix
            if let deviceFix { position = deviceFix }
            else {
                guard let lat = Double(latitude.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "−", with: "-")),
                      let lon = Double(longitude.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "−", with: "-")) else {
                    throw APRSOperationError.invalid("Enter latitude and longitude in decimal degrees, or request your current location.")
                }
                position = try APRSPositionFix(source: .manual, provider: "Entered beacon coordinates", latitude: lat, longitude: lon,
                    timestamp: .now, receivedAt: .now)
            }
            review = try transmitter.prepareBeacon(position: position, symbol: symbol, comment: comment)
            issue = nil; cancelLocation()
        } catch { issue = error.localizedDescription }
    }

    private func submit(_ review: APRSISTransmitController.BeaconReview) {
        guard !sending else { return }
        sending = true; issue = nil
        submissionTask = Task { @MainActor in
            do {
                try await transmitter.submitBeacon(review)
                self.review = nil; submitted = true
            } catch { self.review = nil; issue = error.localizedDescription }
            sending = false; submissionTask = nil
        }
    }

    private func invalidateReviewForDraftChange() {
        guard !sending, let review else { return }
        transmitter.cancelReview(review)
        self.review = nil
        issue = "Beacon fields changed. Review the updated position and symbol before sending."
    }

    private func endPresentation() {
        cancelLocation(); submissionTask?.cancel(); submissionTask = nil
        if let review { transmitter.cancelReview(review) }
        review = nil
    }
    private func receiveLocation() {
        guard requestedLocation, let fix = location.fix else { return }
        do {
            let captured = try APRSPositionFix(source: .device, provider: "This device’s location", latitude: fix.coordinate.latitude,
                longitude: fix.coordinate.longitude, timestamp: fix.timestamp, receivedAt: .now,
                accuracy: fix.horizontalAccuracy)
            latitude = captured.latitudeText; longitude = captured.longitudeText
            deviceFix = captured; requestedLocation = false; location.cancel(); issue = nil
        } catch { issue = error.localizedDescription; cancelLocation() }
    }
    private func cancelLocation() { requestedLocation = false; location.cancel() }
}

@MainActor struct APRSISMessageComposerView: View {
    @ObservedObject var transmitter: APRSISTransmitController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var recipient: String
    @State private var text = ""
    @State private var review: APRSISTransmitController.MessageReview?
    @State private var issue: String?
    var onSubmitted: () -> Void = {}

    init(transmitter: APRSISTransmitController, recipient: String = "", onSubmitted: @escaping () -> Void = {}) {
        self.transmitter = transmitter; _recipient = State(initialValue: recipient); self.onSubmitted = onSubmitted
    }
    var body: some View {
        NavigationStack {
            Form {
                if let review { messageReview(review) }
                else {
                    Section {
                        Text(transmitter.stationSummary).font(.subheadline.weight(.semibold))
                        TextField("Recipient callsign / SSID", text: $recipient)
                            #if os(iOS)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                            #endif
                            .accessibilityLabel("APRS message recipient callsign and SSID")
                        TextField("Message", text: $text, axis: .vertical).lineLimit(3...6)
                            .accessibilityLabel("APRS message text")
                        Text("\(text.utf8.count)/67 ASCII characters")
                            .font(.caption).foregroundStyle(text.utf8.count > 67 ? Color.orange : .secondary)
                    } header: { Text("New Internet message") }
                    footer: { Text("APRS messages are public. Use the recipient’s exact callsign and SSID. Delivery to a radio depends on an eligible Internet gateway.") }
                    Section {
                        Button("Review Message", systemImage: "doc.text.magnifyingglass", action: prepare)
                            .buttonStyle(.borderedProminent).labelStyle(.titleAndIcon)
                            .disabled(!transmitter.ready || transmitter.historyNeedsReset || recipient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.isEmpty)
                        if transmitter.historyNeedsReset, let issue = transmitter.storageError {
                            Text(issue).font(.caption).foregroundStyle(.orange)
                        }
                        if let problem = transmitter.transmitProblem { Text(problem).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if let issue { Section { Text(issue).font(.callout).foregroundStyle(.orange) } }
            }
            .formStyle(.grouped)
            .navigationTitle("APRS-IS Message")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 420, idealHeight: 560)
        #endif
        .onDisappear { cancelReview() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { cancelReview() } }
    }
    private func cancelReview() {
        if let review { transmitter.cancelReview(review) }
        review = nil
    }
    private func messageReview(_ review: APRSISTransmitController.MessageReview) -> some View {
        Group {
            Section("Review message") {
                Label("Send via APRS-IS · \(review.context.callsign)", systemImage: "globe.americas").font(.headline)
                Text("To: \(review.to)").font(.headline)
                Text(review.text).textSelection(.enabled)
                Text(review.packet.tnc2).font(.caption.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let problem = transmitter.reviewProblem(review)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(problem ?? "Single-use review · expires at \(review.expiresAt.formatted(date: .omitted, time: .standard))")
                            .font(.caption).foregroundStyle(problem == nil ? Color.secondary : .orange)
                        Button("Send via APRS-IS", systemImage: "paperplane") {
                            do { _ = try transmitter.confirmSend(review); onSubmitted(); dismiss() }
                            catch { self.review = nil; issue = error.localizedDescription }
                        }
                        .buttonStyle(.borderedProminent).labelStyle(.titleAndIcon).disabled(problem != nil)
                    }
                }
                Button("Edit & Review Again") { transmitter.cancelReview(review); self.review = nil; issue = nil }
            }
        }
    }
    private func prepare() {
        do { review = try transmitter.prepareMessage(to: recipient, text: text); issue = nil }
        catch { issue = error.localizedDescription }
    }
}

/// Callers own scrolling: this content works inside an iPhone List row or the
/// Mac activity panel's ScrollView without introducing another list viewport.
@MainActor struct APRSISMessagesView: View {
    @ObservedObject var transmitter: APRSISTransmitController
    @ObservedObject var inbox: APRSMessageInbox
    var initialRecipient = ""
    @State private var compose: APRSISMessageComposeRequest?
    @State private var showResetOutbox = false
    @State private var resetIssue: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button("New Message", systemImage: "square.and.pencil") {
                compose = .init(recipient: initialRecipient)
            }.buttonStyle(.borderedProminent).controlSize(.large).labelStyle(.titleAndIcon)
                .disabled(!transmitter.ready || transmitter.historyNeedsReset)
            if let problem = transmitter.transmitProblem { Text(problem).font(.caption).foregroundStyle(.secondary) }
            Toggle("Acknowledge messages addressed to this station", isOn: $transmitter.automaticAcknowledgements)
                .disabled(!transmitter.ready)
            Text("Automatic acknowledgements apply to numbered messages for this connected Internet station. They reset when this connection ends.")
                .font(.caption).foregroundStyle(.secondary)
            if let status = transmitter.status { Text(status).font(.caption).foregroundStyle(.secondary) }
            if let status = transmitter.acknowledgementStatus { Text(status).font(.caption).foregroundStyle(.secondary) }
            if let issue = transmitter.storageError { Text(issue).font(.caption).foregroundStyle(.orange) }
            if transmitter.historyNeedsReset {
                Button("Reset Saved Outbox", systemImage: "trash", role: .destructive) { showResetOutbox = true }
                    .buttonStyle(.bordered).controlSize(.large).labelStyle(.titleAndIcon)
            }
            if let resetIssue { Text(resetIssue).font(.caption).foregroundStyle(.orange) }
            outgoing
            Divider()
            received
        }
        .fixedSize(horizontal: false, vertical: true)
        .sheet(item: $compose) { request in
            APRSISMessageComposerView(transmitter: transmitter, recipient: request.recipient)
        }
        .confirmationDialog("Reset saved APRS-IS outbox?", isPresented: $showResetOutbox, titleVisibility: .visible) {
            Button("Reset Outgoing History", role: .destructive) {
                do { try transmitter.resetOutgoingHistory(); resetIssue = nil }
                catch { resetIssue = error.localizedDescription }
            }
        } message: {
            Text("This replaces unreadable outgoing message history on this device. Received messages, radio history and station settings are kept.")
        }
    }
    private var outgoing: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Outgoing messages").font(.headline)
            Text("Submitted means the packet was handed to APRS-IS. Acknowledged by recipient means a matching APRS acknowledgement arrived. Cancelling stops further attempts; a submitted packet cannot be recalled.")
                .font(.caption).foregroundStyle(.secondary)
            if transmitter.records.isEmpty { Text("No outgoing Internet messages.").foregroundStyle(.secondary) }
            ForEach(transmitter.records.prefix(100)) { record in
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(record.from) → \(record.to)").font(.subheadline.weight(.semibold))
                    Text(record.text).textSelection(.enabled)
                    Text(record.delivery.label).font(.subheadline.weight(.semibold))
                        .foregroundStyle(record.delivery == .acknowledged ? Color.green : .secondary)
                    Text("Send via APRS-IS · \(record.from) · \(record.attempts) \(record.attempts == 1 ? "attempt" : "attempts")")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(record.createdAt, style: .time).font(.caption).foregroundStyle(.secondary)
                    if let detail = record.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                    if record.delivery.isPending {
                        Button("Cancel Further Attempts", role: .destructive) { transmitter.cancelMessage(id: record.id) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                Divider()
            }
        }
    }
    private var received: some View {
        let records = inbox.records.filter { $0.direction == .received }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Received messages · latest 100").font(.headline)
            Text("This feed can include messages for other stations, bulletins and acknowledgements.")
                .font(.caption).foregroundStyle(.secondary)
            if records.isEmpty { Text("No received messages retained from this feed.").foregroundStyle(.secondary) }
            ForEach(records.prefix(100)) { record in
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(record.source) → \(record.addressee)").font(.subheadline.weight(.semibold))
                    Text(record.text).textSelection(.enabled)
                    Text(record.lastHeard, style: .time).font(.caption).foregroundStyle(.secondary)
                    APRSMessageOriginView(record: record)
                    Text(record.kind.rawValue.capitalized).font(.caption).foregroundStyle(.secondary)
                    if record.copies > 1 { Text("\(record.copies) matching copies").font(.caption).foregroundStyle(.secondary) }
                    if record.kind == .text {
                        Button("Reply via APRS-IS", systemImage: "arrowshape.turn.up.left") {
                            compose = .init(recipient: record.source)
                        }.labelStyle(.titleAndIcon).disabled(!transmitter.ready)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                Divider()
            }
        }
    }
}

private struct APRSISTransmitSymbolSummary: View {
    let symbol: String
    var body: some View {
        HStack(spacing: 10) {
            APRSStationMapIcon(symbol: symbol, isSelected: false)
            VStack(alignment: .leading, spacing: 3) {
                Text(APRSSymbol(rawValue: symbol)?.name ?? "Choose a symbol").font(.subheadline)
                Text(symbol).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
    }
}

private struct APRSISTransmitSymbolButton: View {
    @Binding var symbol: String
    @State private var showing = false
    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 10) {
                APRSISTransmitSymbolSummary(symbol: symbol)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Beacon symbol, \(APRSSymbol(rawValue: symbol)?.accessibilityDescription ?? symbol)")
        .sheet(isPresented: $showing) { APRSISTransmitSymbolPicker(symbol: $symbol) }
    }
}

/// An Internet beacon picker; radio beacon symbol choices stay independent.
struct APRSISTransmitSymbolPicker: View {
    @Binding var symbol: String
    @Environment(\.dismiss) private var dismiss
    @State private var table: APRSSymbol.Table
    @State private var selectedBase: String
    @State private var overlay: String
    @State private var query = ""
    init(symbol: Binding<String>) {
        _symbol = symbol
        let value = APRSSymbol(rawValue: symbol.wrappedValue)
        _table = State(initialValue: value?.table ?? .primary)
        _selectedBase = State(initialValue: value?.baseCode ?? "/>")
        _overlay = State(initialValue: value?.overlay ?? "")
    }
    private func code(_ value: APRSSymbol) -> String {
        value.table == .alternate && !overlay.isEmpty ? overlay + value.character : value.rawValue
    }
    private var selected: String {
        guard let value = APRSSymbol(rawValue: selectedBase) else { return "/>" }
        return code(value)
    }
    private var symbols: [APRSSymbol] {
        APRSSymbol.symbols(in: table).filter {
            query.isEmpty || $0.name.localizedStandardContains(query)
                || $0.rawValue.localizedStandardContains(query) || code($0).localizedStandardContains(query)
        }
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    APRSISTransmitSymbolSummary(symbol: selected)
                    Picker("Table", selection: $table) {
                        ForEach(APRSSymbol.Table.allCases) { Text($0.label).tag($0) }
                    }.pickerStyle(.segmented)
                    if table == .alternate {
                        Picker("Overlay", selection: $overlay) {
                            Text("None").tag("")
                            ForEach(Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init), id: \.self) {
                                Text($0).tag($0)
                            }
                        }.pickerStyle(.menu)
                    }
                    Button("Use This Symbol") { symbol = selected; dismiss() }
                        .buttonStyle(.borderedProminent)
                }
                Section("\(symbols.count) symbol slots") {
                    ForEach(symbols) { value in
                        Button { selectedBase = value.rawValue } label: {
                            HStack(spacing: 10) {
                                APRSISTransmitSymbolSummary(symbol: code(value))
                                Spacer(minLength: 8)
                                if selected == code(value) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(APRSSymbol(rawValue: code(value))?.accessibilityDescription ?? code(value))
                        .accessibilityAddTraits(selected == code(value) ? .isSelected : [])
                    }
                }
                Section("Copyright & licenses") {
                    Text(APRSSymbolCatalog.credits).font(.caption).textSelection(.enabled)
                }
            }
            .navigationTitle("Beacon Symbol")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .searchable(text: $query, prompt: Text("Find a name or symbol code"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onChange(of: table) { _, value in selectedBase = value == .primary ? "/>" : "\\&"; overlay = "" }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 540, idealHeight: 680)
        #endif
    }
}
