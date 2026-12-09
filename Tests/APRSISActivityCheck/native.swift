import AppKit
import Foundation
@testable import SkywaveSDR

@MainActor private final class ActivityWire: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var starts: [(String, UInt16)] = []
    var controls: [String] = []
    var cancellations = 0
    var delayUpdates = false
    var updateError: String?
    private var completions: [@MainActor @Sendable (String?) -> Void] = []
    private var call = ""
    func start(host: String, port: UInt16) { starts.append((host, port)) }
    func login(configuration: APRSISConfiguration, version: String, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        call = configuration.callsign
        controls.append(try! configuration.loginLine(version: version)); completion(nil)
    }
    func updateSubscription(_ subscription: APRSISSubscription, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        controls.append(try! subscription.controlLine())
        if delayUpdates { completions.append(completion) } else { completion(updateError) }
    }
    func finishUpdate() { let completion = completions.removeFirst(); completion(updateError) }
    func cancel() { cancellations += 1 }
    func line(_ text: String) { onEvent?(.bytes(Data((text + "\r\n").utf8))) }
    func connect() {
        onEvent?(.ready); line("# javAPRSSrvr activity-QA")
        line("# logresp \(call) unverified, server ACTIVITY-QA")
    }
}

@MainActor private protocol ActivityService: AnyObject {
    var client: APRSISSession { get }
    var tools: APRSLocalToolsStore { get }
    var inbox: APRSMessageInbox { get }
    var settings: APRSISSettings { get set }
    var watchlist: APRSISWatchlist { get }
    var feedPresets: APRSISFeedPresetStore { get }
    var activeConfiguration: APRSISConfiguration? { get }
    var liveFeedProblem: String? { get }
    var hasPendingFeedChanges: Bool { get }
    func connect() throws
    func applyFeed() throws
    func applyMapArea(range: APRSISSubscription.Range) throws
    func addWatchedCallsignsToFeed() throws
    func loadFeedPreset(id: UUID) throws
    func stop(reason: String)
}
extension MacAPRSISService: ActivityService {}
extension PhoneAPRSISService: ActivityService {}

@MainActor private final class ActivityState {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var wires: [ActivityWire] = []
    var alerts: [APRSWatchAlert] = []
}
@MainActor private final class CompletionState { var done = false }

@_cdecl("aprs_is_activity_check_main") func aprsISActivityCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        let completion = CompletionState()
        Task { @MainActor in
            do { try await runChecks(); completion.done = true }
            catch { preconditionFailure("APRS-IS activity check failed: \(error)") }
        }
        let deadline = Date().addingTimeInterval(60)
        while !completion.done && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
        precondition(completion.done, "Activity checks timed out")
        return 0
    }
}

@MainActor private func runChecks() async throws {
    var count = 0
    func check(_ value: @autoclosure () -> Bool, _ message: String) { precondition(value(), message); count += 1 }
    func rejects(_ message: String, _ action: () throws -> Void) {
        do { try action(); preconditionFailure(message) } catch { count += 1 }
    }
    let suite = "APRSISActivityQA." + UUID().uuidString, prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
    func encoded<T: Encodable>(_ value: T) -> Data { try! encoder.encode(value) }
    let state = ActivityState()
    let rfWatch = APRSWatchlist(preferences: prefs, now: { state.now }, notify: { _ in preconditionFailure("Internet input produced RF alert") },
        requestPermission: { true }, preferenceKey: "RF-watch")
    try rfWatch.add("N0PEER"); await rfWatch.setEnabled(true)
    let macWatch = APRSISWatchlist(preferences: prefs, preferenceKey: MacAPRSISService.watchlistKey, now: { state.now },
        notify: { state.alerts.append($0) }, requestPermission: { true })
    let phoneWatch = APRSISWatchlist(preferences: prefs, preferenceKey: PhoneAPRSISService.watchlistKey, now: { state.now },
        notify: { state.alerts.append($0) }, requestPermission: { true })
    try macWatch.add("N0PEER"); try phoneWatch.add("N0PEER")
    await macWatch.setEnabled(true); await phoneWatch.setEnabled(true)
    let macState = ActivityState(), phoneState = ActivityState()
    let macClient = APRSISSession(transportFactory: { let wire = ActivityWire(); macState.wires.append(wire); return wire }, now: { state.now }, automaticMonitoring: false)
    let phoneClient = APRSISSession(transportFactory: { let wire = ActivityWire(); phoneState.wires.append(wire); return wire }, now: { state.now }, automaticMonitoring: false)
    let mac = MacAPRSISService(client: macClient, preferences: prefs, watchlist: rfWatch, observesLifecycle: false, internetWatchlist: macWatch)
    let phone = PhoneAPRSISService(client: phoneClient, preferences: prefs, watchlist: rfWatch, internetWatchlist: phoneWatch)
    check(mac.watchlist !== phone.watchlist && mac.tools.watchlist === rfWatch && phone.tools.watchlist === rfWatch,
        "Mac/phone Internet lists are separate from each other and the original RF list")
    check(macState.wires.isEmpty && phoneState.wires.isEmpty && state.alerts.isEmpty,
        "Constructing production services does not connect, replay history or alert")
    prefs.set("N0RF-7", forKey: "aprsStationCallsign"); prefs.set("WIDE1-1", forKey: "aprsTransmitPath")
    prefs.set(true, forKey: "aprsAllowKISSTransmit")
    let protected = ["aprsStationCallsign", "aprsTransmitPath", "aprsAllowKISSTransmit"].map { String(describing: prefs.object(forKey: $0)) }
    for (label, service, wires) in [("Mac", mac as any ActivityService, macState), ("phone", phone as any ActivityService, phoneState)] {
        var draft = APRSISSettings(); draft.callsign = label == "Mac" ? "N0MAC-IS" : "N0PHN-IP"
        draft.useArea = false; draft.callsigns = "N0PEER"; draft.useCustomServer = true; draft.host = "example.invalid"; draft.port = "14580"
        service.settings = draft
        let early = APRSPacket(tnc2: "N0PEER>APRS:!4000.00N/07500.00W>before connection")!
        service.client.onPacket?(early)
        check(service.watchlist.lastSeen.isEmpty && service.tools.history.stations.isEmpty,
            "\(label): inactive callback cannot create sighting or archive data")
        rejects("\(label): disconnected Apply is refused") { try service.applyFeed() }
        try service.connect()
        check(wires.wires.count == 1 && service.liveFeedProblem != nil, "\(label): explicit Connect opens one transport and Apply waits for login")
        rejects("\(label): handshake Apply is refused") { try service.applyFeed() }
        let wire = wires.wires[0]; wire.connect()
        check(service.client.connected && service.tools.isReceiving && service.liveFeedProblem == nil && !service.hasPendingFeedChanges,
            "\(label): accepted receive-only login exposes a matching active feed")
        let baselineAlerts = state.alerts.count
        wire.line("N0PEER>APRS,TCPIP*,qAC,SERVER:!4000.00N/07500.00W>live")
        check(service.watchlist.lastSeen["N0PEER"] == state.now && state.alerts.count == baselineAlerts + 1,
            "\(label): only a live accepted Internet packet establishes Internet activity")
        state.now += 1; wire.line("N0PEER>APRS,TCPIP*,qAC,SERVER:!4000.00N/07500.00W>live")
        check(state.alerts.count == baselineAlerts + 1 && rfWatch.lastHeard.isEmpty && rfWatch.recent.isEmpty,
            "\(label): duplicate Internet packets do not repeat alerts or become RF evidence")
        let history = encoded(service.tools.history), packets = service.tools.sessionPacketCount
        let firstConfiguration = service.activeConfiguration!
        service.settings.useArea = true; service.settings.latitude = "40"; service.settings.longitude = "-75"
        service.settings.radiusKM = 100; service.settings.callsigns = "N0PEER, N0NET"
        check(service.hasPendingFeedChanges && wire.controls.count == 1 && service.activeConfiguration == firstConfiguration,
            "\(label): editing fields is draft-only until explicit Apply")
        try service.applyFeed()
        let expectedAppliedFilter = try service.activeConfiguration!.effectiveSubscription.controlLine()
        check(wire.controls.count == 2 && wire.controls.last == expectedAppliedFilter,
            "\(label): Apply submits the typed incoming filter on the existing socket")
        check(service.client.connected && wire.starts.count == 1 && wire.cancellations == 0 && !service.hasPendingFeedChanges
            && service.activeConfiguration == service.client.configuration, "\(label): Apply retains the socket and updates the requested active configuration")
        check(encoded(service.tools.history) == history && service.tools.sessionPacketCount == packets && service.inbox.records.isEmpty,
            "\(label): Apply never clears history/counters, replays sightings or sends messages")
        if let mac = service as? MacAPRSISService {
            check(mac.snapshot().internet?.filter == mac.client.filterText, "Mac remote snapshot follows the updated requested filter")
        }
        try service.applyFeed()
        check(wire.controls.count == 2, "\(label): applying the same feed again produces no redundant protocol write")
        let validDraft = service.settings, active = service.activeConfiguration
        service.settings.latitude = "nan"
        rejects("\(label): invalid coordinate Apply is atomic") { try service.applyFeed() }
        check(service.liveFeedProblem != nil && service.hasPendingFeedChanges && service.activeConfiguration == active && wire.controls.count == 2,
            "\(label): invalid drafts leave the active request and socket unchanged")
        service.settings = validDraft; service.settings.callsign = "N0OTHER"
        rejects("\(label): login identity cannot change live") { try service.applyFeed() }
        service.settings = validDraft; service.settings.host = "other.invalid"
        rejects("\(label): server cannot change live") { try service.applyFeed() }
        service.settings = validDraft; service.settings.port = "14581"
        rejects("\(label): port cannot change live") { try service.applyFeed() }
        check(service.activeConfiguration == active && wire.controls.count == 2 && wire.starts.count == 1,
            "\(label): identity and endpoint edits cannot replace or retarget the running session")
        service.settings = validDraft; service.settings.callsign = "  " + validDraft.callsign.lowercased() + " "
        service.settings.host = " EXAMPLE.INVALID "; service.settings.port = " 14580 "
        try service.applyFeed()
        check(wire.controls.count == 2, "\(label): harmless effective identity/server formatting is accepted without reconnecting")
        service.settings = validDraft
        try service.watchlist.add("N0WATCH")
        try service.addWatchedCallsignsToFeed()
        check((try? service.settings.subscription)?.callsigns == ["N0NET", "N0PEER", "N0WATCH"] && wire.controls.count == 2,
            "\(label): explicit watch inclusion stages a canonical union without applying or dropping existing sources")
        try service.applyFeed()
        check(wire.controls.count == 3 && service.activeConfiguration?.subscription.callsigns.contains("N0WATCH") == true,
            "\(label): watched sources enter the actual feed only after Apply")
        for index in 0..<33 { try service.watchlist.add(String(format: "N%04d", index)) }
        let beforeOverflow = encoded(service.settings)
        rejects("\(label): watch union above32 sources cannot be truncated") { try service.addWatchedCallsignsToFeed() }
        check(encoded(service.settings) == beforeOverflow && wire.controls.count == 3,
            "\(label): failed watch inclusion preserves exact draft and active filter")
        let preset = try service.feedPresets.save(name: "Another area", subscription: .init(callsigns: ["N0PRESET"]))
        let beforePreset = service.activeConfiguration
        try service.loadFeedPreset(id: preset)
        check(service.settings.callsign == validDraft.callsign && service.settings.host == validDraft.host && service.activeConfiguration == beforePreset
            && wire.controls.count == 3 && service.hasPendingFeedChanges, "\(label): connected preset load stages only subscription fields")
        try service.applyFeed()
        check(wire.controls.count == 4 && service.activeConfiguration?.subscription.callsigns == ["N0PRESET"],
            "\(label): applying a loaded preset updates the feed without disconnecting")
        wire.delayUpdates = true
        service.settings.callsigns = "N0ONE"; try service.applyFeed()
        service.settings.callsigns = "N0TWO"; try service.applyFeed()
        check(wire.controls.count == 5 && service.activeConfiguration?.subscription.callsigns == ["N0TWO"],
            "\(label): quick edits serialize filter writes while retaining newest requested subscription")
        wire.finishUpdate()
        let expectedCoalescedFilter = try service.activeConfiguration!.effectiveSubscription.controlLine()
        check(wire.controls.count == 6 && wire.controls.last == expectedCoalescedFilter, "\(label): completing an in-flight filter sends the newest request next")
        wire.finishUpdate()
        let stale = wire.onEvent, sightingsBefore = service.watchlist.lastSeen, alertsBefore = state.alerts.count
        wire.onEvent?(.closed("simulated disconnect"))
        service.settings.callsigns = "N0DRAFT"
        rejects("\(label): reconnect backoff Apply is refused") { try service.applyFeed() }
        stale?(.bytes(Data("N0PEER>APRS:>stale\r\n".utf8)))
        service.client.onPacket?(early)
        check(service.watchlist.lastSeen == sightingsBefore && state.alerts.count == alertsBefore,
            "\(label): stale/backoff callbacks cannot manufacture Internet sightings")
        state.now += 3; service.client.checkTimeouts(at: state.now)
        check(wires.wires.count == 2, "\(label): existing bounded reconnect policy creates one replacement transport")
        let replacement = wires.wires[1]; replacement.connect()
        let expectedReconnectedFilter = try service.activeConfiguration!.effectiveSubscription.filterText
        check(replacement.controls.count == 1 && replacement.controls[0].hasSuffix(" filter \(expectedReconnectedFilter)\r\n")
            && service.client.configuration?.subscription.callsigns == ["N0TWO"], "\(label): reconnect uses the last requested feed, never an unapplied draft")
        check(encoded(service.tools.history) == history && state.alerts.count == alertsBefore,
            "\(label): reconnect/history presentation never replays alerts")
        replacement.updateError = "simulated write failure"
        service.settings.callsigns = "N0FAIL"; try service.applyFeed()
        check(service.client.phase == .reconnecting && service.client.status.contains("filter could not be submitted")
            && service.activeConfiguration?.subscription.callsigns == ["N0FAIL"], "\(label): filter write failure enters existing bounded recovery with the requested feed")
        service.stop(reason: "QA stop")
        let finalAlerts = state.alerts.count, finalSeen = service.watchlist.lastSeen
        service.client.onPacket?(early)
        check(!service.client.running && !service.tools.isReceiving && service.watchlist.lastSeen == finalSeen && state.alerts.count == finalAlerts,
            "\(label): stopping invalidates live input without clearing saved map/history data")
        check((wire.controls + replacement.controls).allSatisfy { ($0.hasPrefix("user ") && $0.contains(" pass -1 ")) || $0.hasPrefix("#filter ") },
            "\(label): all outbound operations remain receive-only login or server filter controls")
    }
    phone.setForeground(false)
    rejects("Phone background Apply remains refused") { try phone.applyFeed() }
    phone.setForeground(true)
    check(!phone.client.running && phoneState.wires.count == 2, "Phone foreground return does not reconnect automatically")
    check(["aprsStationCallsign", "aprsTransmitPath", "aprsAllowKISSTransmit"].map { String(describing: prefs.object(forKey: $0)) } == protected,
        "Watchlists and live feed updates preserve RF identity, path and transmit opt-in")

    for label in ["Mac", "Phone"] {
        let mapState = ActivityState()
        let session = APRSISSession(transportFactory: { let wire = ActivityWire(); mapState.wires.append(wire); return wire },
            now: { state.now }, automaticMonitoring: false)
        let service: any ActivityService = label == "Mac"
            ? MacAPRSISService(client: session, preferences: prefs, watchlist: rfWatch, observesLifecycle: false, internetWatchlist: macWatch)
            : PhoneAPRSISService(client: session, preferences: prefs, watchlist: rfWatch, internetWatchlist: phoneWatch)
        var initial = APRSISSettings()
        initial.callsign = "N0MAP-IS"; initial.useArea = false; initial.callsigns = "N0PEER"
        service.settings = initial
        let area = APRSISSubscription.Range(center: .init(latitude: 40, longitude: -75), radiusKM: 25)
        let disconnected = encoded(service.settings)
        rejects("\(label): map shortcut cannot connect implicitly") { try service.applyMapArea(range: area) }
        check(mapState.wires.isEmpty && encoded(service.settings) == disconnected, "\(label): disconnected map apply is atomic and opens no socket")
        // Disconnected selection changes only area settings, even if another
        // field is not yet valid. Connect remains an explicit later action.
        var selected = initial; selected.callsigns = "BAD/INPUT"
        selected = try selected.applying(range: area)
        check(selected.radiusKM == 25 && selected.callsigns == "BAD/INPUT" && mapState.wires.isEmpty,
              "\(label): selecting a disconnected area preserves unrelated pending settings")
        try service.connect()
        rejects("\(label): map apply waits for completed login") { try service.applyMapArea(range: area) }
        let wire = mapState.wires[0]; wire.connect()
        wire.line("N0PEER>APRS:!4000.00N/07500.00W>retained")
        let retained = encoded(service.tools.history), packetCount = session.packetCount
        service.settings.callsigns = "N0PENDING"
        try service.applyMapArea(range: area)
        check(service.activeConfiguration?.subscription.callsigns == ["N0PEER"] && service.activeConfiguration?.subscription.range == area,
              "\(label): Receive This Map Area changes only the active area")
        check(service.settings.callsigns == "N0PENDING" && service.hasPendingFeedChanges,
              "\(label): pending followed callsigns remain unapplied and visible")
        let expectedMapFilter = try service.activeConfiguration!.effectiveSubscription.controlLine()
        check(wire.controls.count == 2 && wire.controls.last == expectedMapFilter
              && mapState.wires.count == 1 && session.packetCount == packetCount && encoded(service.tools.history) == retained,
              "\(label): immediate area request keeps socket, packet count and history")
        service.settings.callsigns = "BAD/INPUT"
        let area50 = APRSISSubscription.Range(center: area.center, radiusKM: 50)
        try service.applyMapArea(range: area50)
        check(service.activeConfiguration?.subscription.callsigns == ["N0PEER"] && service.settings.callsigns == "BAD/INPUT"
              && service.settings.radiusKM == 50 && service.hasPendingFeedChanges,
              "\(label): malformed unapplied callsigns neither block nor leak into a valid map request")
        let beforeInvalid = encoded(service.settings), activeBeforeInvalid = service.activeConfiguration, controls = wire.controls.count
        rejects("\(label): invalid map ranges are refused") {
            try service.applyMapArea(range: .init(center: area.center, radiusKM: 0))
        }
        check(encoded(service.settings) == beforeInvalid && service.activeConfiguration == activeBeforeInvalid && wire.controls.count == controls,
              "\(label): rejected map range changes no settings, active filter or transport")
        service.settings.callsign = "N0OTHER"
        rejects("\(label): map shortcut cannot change login identity") { try service.applyMapArea(range: area) }
        check(wire.controls.count == controls && service.activeConfiguration == activeBeforeInvalid,
              "\(label): fixed connection identity survives rejected map shortcut")
        service.settings = try initial.applying(range: area50)
        try service.applyMapArea(range: area50)
        check(!service.hasPendingFeedChanges && wire.controls.count == controls,
              "\(label): choosing the already requested area sends no duplicate filter")
        service.settings.callsigns = "N0PENDING"
        try service.applyFeed()
        check(service.activeConfiguration?.subscription.callsigns == ["N0PENDING"] && !service.hasPendingFeedChanges,
              "\(label): only explicit Apply Feed submits the other edited fields")
        if let phone = service as? PhoneAPRSISService {
            phone.setForeground(false)
            rejects("Phone background map shortcut stays blocked") { try phone.applyMapArea(range: area) }
            phone.setForeground(true)
            check(!session.running && mapState.wires.count == 1, "Phone return does not reconnect a map shortcut")
        } else { service.stop(reason: "Map shortcut QA done") }
    }
    print("PASS: \(count) production Mac/phone APRS-IS activity assertions; explicit live filters, atomic drafts, serialized recovery, Internet watch alerts and RF/lifecycle isolation. Fake transports; no notifications, public APRS service or physical radio.")
}
