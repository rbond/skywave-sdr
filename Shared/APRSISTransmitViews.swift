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
    var localCallsign: String? = nil
    @State private var showingHistory = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("APRS-IS Beacon", systemImage: "location.circle").font(.headline)
            Text(transmitter.stationSummary).font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Text("Beacon Now reviews and sends one position. Automatic beaconing starts only after you review and arm a timed session.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            APRSISBeaconButton(transmitter: transmitter)
            Button("Sent Beacon History & Export…", systemImage: "clock.arrow.circlepath") { showingHistory = true }
                .buttonStyle(.bordered).labelStyle(.titleAndIcon)
            if let error = transmitter.beaconHistory.storageError {
                Text(error).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            APRSISAutomaticBeaconPanel(automatic: transmitter.automatic)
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
        .sheet(isPresented: $showingHistory) {
            APRSISBeaconHistoryView(store: transmitter.beaconHistory,
                currentCallsign: localCallsign ?? transmitter.conversationCallsign)
        }
    }
}

/// Direct Internet controls never acquire a radio writer or a feed-area center.
@MainActor struct APRSISBeaconButton: View {
    @ObservedObject var transmitter: APRSISTransmitController
    @State private var showing = false
    var body: some View {
        Button("Beacon Now", systemImage: "location.circle") { showing = true }
            .buttonStyle(.bordered).controlSize(.large).labelStyle(.titleAndIcon)
            .disabled(!transmitter.ready || transmitter.automatic.armed)
            .help(transmitter.beaconProblem ?? "Review one position beacon sent via APRS-IS")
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
            .studioDetailPage("APRS-IS Beacon", symbol: "location.circle", subtitle: "Position and symbol for Internet submission")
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

/// Draft validation only; the existing controller remains the send authority.
@MainActor enum APRSISMessageDraftValidation {
    static func problem(transmitter: APRSISTransmitController, recipient: String, text: String) -> String? {
        if transmitter.historyNeedsReset { return transmitter.storageError ?? "Reset the saved APRS-IS outbox before sending." }
        if let issue = transmitter.transmitProblem { return issue }
        guard let station = transmitter.conversationCallsign else { return "Connect an APRS-IS station before reviewing a message." }
        do {
            let recipient = try APRSISCallsign.normalized(recipient)
            guard !["ALL", "CQ", "QST", "BEACON", "ID"].contains(recipient), !recipient.hasPrefix("BLN"), !text.hasPrefix("?") else {
                return "Choose an individual station and personal message. Group messages and queries are not supported."
            }
            _ = try APRSISOutboundPacket.message(from: station, to: recipient, text: text, identifier: "AA")
            return nil
        } catch { return error.localizedDescription }
    }
}

@MainActor struct APRSISMessageDraftFields: View {
    @ObservedObject var transmitter: APRSISTransmitController
    @Binding var recipient: String
    @Binding var text: String
    var library: APRSMessageLibrary? = nil
    var issue: String? = nil
    var focusMessage: FocusState<Bool>.Binding? = nil
    let review: @MainActor () -> Void
    private var problem: String? { APRSISMessageDraftValidation.problem(transmitter: transmitter, recipient: recipient, text: text) }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Send via APRS-IS · Internet").font(.subheadline.weight(.semibold))
            APRSMessageComposerFields(recipient: $recipient, text: $text, library: library,
                canReview: problem == nil,
                problem: issue ?? ((!recipient.isEmpty || !text.isEmpty) ? problem : transmitter.transmitProblem),
                focusMessage: focusMessage, review: review)
            Text("APRS messages are public. Use the recipient's exact callsign and SSID. Delivery to a radio depends on an eligible Internet gateway.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Shared frozen presentation with the original APRS-IS review and send authority.
@MainActor struct APRSISMessageReviewScreen: View {
    @ObservedObject var transmitter: APRSISTransmitController
    let review: APRSISTransmitController.MessageReview
    let onSubmitted: @MainActor () -> Void
    let onCancelled: @MainActor () -> Void
    let onEdit: @MainActor () -> Void
    let onFailure: @MainActor (String) -> Void
    var body: some View {
        APRSMessageReviewPage(station: review.context.callsign, recipient: review.to, text: review.text,
            routeSummary: "Send via APRS-IS · Internet", packet: review.packet.tnc2,
            policy: "Up to four bounded attempts. Only a matching recipient acknowledgement confirms delivery. Single-use review expires at \(review.expiresAt.formatted(date: .omitted, time: .standard)).",
            problem: { transmitter.reviewProblem(review) }, send: {
                do { _ = try transmitter.confirmSend(review); onSubmitted() }
                catch { transmitter.cancelReview(review); onFailure(error.localizedDescription) }
            }, cancel: {
                transmitter.cancelReview(review); onCancelled()
            }, edit: {
                transmitter.cancelReview(review); onEdit()
            })
            .onDisappear { transmitter.cancelReview(review) }
    }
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
    var library: APRSMessageLibrary? = nil

    init(transmitter: APRSISTransmitController, recipient: String = "", onSubmitted: @escaping () -> Void = {}, library: APRSMessageLibrary? = nil) {
        self.transmitter = transmitter; _recipient = State(initialValue: recipient)
        self.onSubmitted = onSubmitted; self.library = library
    }
    var body: some View {
        VStack(spacing: 0) {
            if let review {
                APRSISMessageReviewScreen(transmitter: transmitter, review: review,
                    onSubmitted: { onSubmitted(); dismiss() },
                    onCancelled: { self.review = nil; dismiss() },
                    onEdit: { self.review = nil; issue = nil },
                    onFailure: { self.review = nil; issue = $0 })
            } else {
                NavigationStack {
                    Form {
                        Section("Connection and station") { Text(transmitter.stationSummary) }
                        Section("Compose") {
                            APRSISMessageDraftFields(transmitter: transmitter, recipient: $recipient, text: $text,
                                library: library, issue: issue, review: prepare)
                        }
                    }
                    .formStyle(.grouped).studioDetailPage("APRS-IS Message", symbol: "text.bubble", subtitle: "Internet message · Review before sending")
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 420, idealHeight: 560)
        #endif
        .onDisappear { cancelReview() }
        .onChange(of: recipient) { _, _ in cancelReview() }
        .onChange(of: text) { _, _ in cancelReview() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { cancelReview() } }
    }
    private func cancelReview() {
        if let review { transmitter.cancelReview(review) }
        review = nil
    }
    private func prepare() {
        do { review = try transmitter.prepareMessage(to: recipient, text: text); issue = nil }
        catch { issue = error.localizedDescription }
    }
}

/// Threaded Internet conversations reuse the existing sender and received inbox.
@MainActor struct APRSISMessagesView: View {
    @ObservedObject var transmitter: APRSISTransmitController
    @ObservedObject var inbox: APRSMessageInbox
    var initialRecipient = ""
    var localCallsign: String? = nil
    var library: APRSMessageLibrary? = nil

    var body: some View {
        APRSISConversationContent(transmitter: transmitter, inbox: inbox, readStatus: transmitter.conversations,
            localCallsign: localCallsign ?? transmitter.conversationCallsign, initialRecipient: initialRecipient, library: library)
    }
}

struct APRSISTransmitSymbolSummary: View {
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

struct APRSISTransmitSymbolButton: View {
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
            .studioDetailPage("Beacon Symbol", symbol: "square.grid.3x3", subtitle: "Choose the map marker for this station")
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
