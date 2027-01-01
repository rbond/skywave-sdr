import SwiftUI
@testable import SkywaveSDR

// Deliberately has no transport, active audio, credentials, radio or network browser.
struct RemoteMac: Identifiable {
    let name = "Studio Mac"
    var id: String { name }
}
struct SamplePublisher { let problem: String? = nil }
struct RemoteLiveActivityNotice: View {
    let activity: Bool
    var body: some View { EmptyView() }
}
struct RadtelPhoneRadioSetupView: View {
    var body: some View { Text("Unexpected direct route").onAppear { preconditionFailure("Wrong radio route") } }
}
@MainActor final class RemoteClient: ObservableObject {
    var radio: RemoteRadioStatus?
    let playbackEqualizer = PlaybackEqualizer()
    let spectrum = RemoteSpectrumModel()
    let spectrumSupported = true, receiverSelectionSupported = true
    var songIdentification: RemoteSongIdentificationState?
    var connected = true, listening = false, connecting = false, showLiveActivity = true
    let signalControlsSupported = true, songIdentificationSupported = true, kenwoodListeningSupported = true
    let audioDiagnostics = "Available", liveActivity = false, macs = [RemoteMac()]
    var audioSample = RemoteAudioDiagnostics()
    func liveAudioDiagnostics() -> RemoteAudioDiagnostics? { audioSample }
    var connectionStatus: String { connected ? "Connected to Studio Mac" : "Choose a Mac" }
    var connectedMacName: String? { connected ? macs.first?.name : nil }
    func connect(to: RemoteMac, key: String) { unexpected() }
    func disconnect() { unexpected() }
    func forget(_ mac: RemoteMac) { unexpected() }
    func selectReceiver(_ id: String) { unexpected() }
    func selectKenwoodListeningBand(_ band: Int) { unexpected() }
    func startKenwoodListening() { unexpected() }
    func tune(frequency: UInt32, mode: String) { unexpected() }
    func stopRadio() { unexpected() }
    func setListening(_ state: Bool) { unexpected() }
    func openSongIdentification() { unexpected() }
    func closeSongIdentification() { unexpected() }
    func identifySong() { unexpected() }
    func cancelSongIdentification() { unexpected() }
    func requestSongDetails() { unexpected() }
    func setSignalControls(_ controls: RemoteSignalControls, updateGain: Bool = false, updateSquelch: Bool = false) { unexpected() }
    private func unexpected() { preconditionFailure("Presentation invoked a connection, radio or song callback") }
}

@MainActor func checkPhoneRadio() async throws {
    let client = RemoteClient()
    client.connected = false
    let liveDesk = LiveReceiverDesk(client: client, spectrum: false) { _ in preconditionFailure("Unexpected route") }
    try await capturePhone(liveDesk.withHeader(client), "offline", liveOnly: true)
    try await capturePhone(PhoneConnectionFixture(client: client), "connection")
    try await capturePhone(PhoneConnectionFixture(client: client, pair: true), "pair")
    let desk = RemoteRadioView(client: client, connect: { preconditionFailure("Unexpected connection") })
    try await capturePhone(desk, "offline")
    let receiver = RemoteReceiverChoice(id: "sdr:1", name: "SDRplay", kind: "sdr", available: true, detail: "Available")
    var state = RemoteRadioStatus(receiver: "SDRplay RSP2pro", detail: "Through Studio Mac", running: true,
        receiving: true, canControl: true, frequency: 94_900_000, mode: "Broadcast FM",
        minimumFrequency: 87_500_000, maximumFrequency: 108_000_000, step: 200_000,
        modes: ["Broadcast FM", "HD Radio / IBOC"], profile: "Atlanta", pinCount: 2,
        pins: [.init(frequency: 94_900_000, mode: "Broadcast FM", name: "The Bull"),
               .init(frequency: 99_700_000, mode: "Broadcast FM", name: "Local FM")],
        receivers: [receiver], selectedReceiverID: receiver.id)
    precondition(PhoneTuningReadout.matchingStation(state) == "The Bull")
    precondition(PhoneTuningReadout.digits(state.frequency) == "94.900")
    precondition(PhoneTuningReadout.digits(14_074_005) == "14.074005")
    client.connected = true
    client.radio = state
    try await checkLiveDesk(client: client, radio: state, desk: liveDesk)
    try await capturePhone(desk, "radio", height: 1030)
    client.playbackEqualizer.apply(.speech)
    try await capturePhone(LiveEqualizerSheet(equalizer: client.playbackEqualizer, receiver: state.receiver),
                           "equalizer", height: 570, liveOnly: true)
    try await capturePhone(PlaybackEqualizerPanel(equalizer: client.playbackEqualizer, sampleRate: 48_000)
        .padding(20), "equalizer", height: 490)
    precondition(client.playbackEqualizer.settings.preset == .speech)
    state.mode = "HD Radio / IBOC"
    state.frequency = 99_700_000
    precondition(PhoneTuningReadout.matchingStation(state) == "Local FM")
    state.mode = "USB"
    precondition(PhoneTuningReadout.matchingStation(state) == nil)
    let kenwood = RemoteReceiverChoice(id: "kenwood:1", name: "Kenwood TH-D74", kind: "kenwood", available: true, detail: "USB")
    state.receiver = kenwood.name
    state.receivers = [kenwood]
    state.selectedReceiverID = kenwood.id
    state.minimumFrequency = 100_000
    state.maximumFrequency = 470_000_000
    state.frequency = 146_520_000
    state.step = 5000
    state.listeningBand = 1
    state.pins = []
    state.pinCount = 0
    state.modes = ["FM", "NFM"]
    state.mode = "FM"
    state.kenwoodBands = [0, 1].map { band in
        .init(band: band, frequency: band == 0 ? 144_390_000 : 146_520_000,
              mode: 0, memoryMode: 0, squelch: 2, power: 1, readAt: Date(), isDataBand: band == 0)
    }
    client.radio = state
    try await capturePhone(desk, "kenwood", height: 1060)
    try await capturePhone(liveDesk, "kenwood", liveOnly: true)
    state.dstarAudio = .init(sessionID: UUID(), phase: .listening)
    client.radio = state
    try await capturePhone(desk, "dstar", height: 990)
    try await capturePhone(liveDesk, "dstar", liveOnly: true)
}

@MainActor func checkPhoneSetup() async throws {
    try await capturePhone(NavigationStack { RadioSetupGuideView() }, "setup")
    for (radio, name) in [(RadioSetupRadio.kenwood, "kenwood"), (.radtel, "radtel"), (.rtlSDR, "rtl"), (.sdrplay, "sdrplay")] {
        try await capturePhone(RadioSetupRadioView(radio: radio), "setup-" + name)
    }
    try await capturePhone(SatelliteWidgetHelpView(), "widget")
    try await capturePhone(SignalControlsHelpView(), "control-help")
    let snapshot = RadioDiagnosticSnapshot(connection: .ferriteBluetooth)
    let target = RadioDiagnosticTarget(id: "fixture", title: "Radtel · Bluetooth") { snapshot }
    try await capturePhone(RadioDiagnosticsView(targets: [target], showsDone: true), "diagnostics")
    let report = RadioDiagnosticReport(snapshot: snapshot, symptom: .overview)
    try await capturePhone(DiagnosticReportPreview(text: report.text()), "support-report")
    try await capturePhone(APRSSymbolReferenceView(), "aprs-symbols")

    let suite = "com.skywave.check.contacts." + UUID().uuidString
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let library = APRSMessageLibrary(preferences: preferences)
    let contact = try library.saveContact(name: "Field station", callsign: "N0PEER-9", favorite: true)
    let message = try library.saveQuickMessage(title: "Check in", text: "Checking in at the trailhead.")
    let saved = preferences.data(forKey: APRSMessageLibrary.storageKey)
    try await capturePhone(APRSMessageLibraryView(library: library), "aprs-contacts")
    try await capturePhone(APRSContactEditor(library: library, contact: contact), "aprs-edit-contact", height: 480)
    try await capturePhone(APRSMessageLibraryView(library: library, tab: .quickMessages), "aprs-quick-messages")
    try await capturePhone(APRSQuickMessageEditor(library: library, message: message), "aprs-edit-message", height: 490)
    guard let saved, saved == preferences.data(forKey: APRSMessageLibrary.storageKey) else {
        throw RadioError.message("Opening the message library changed a saved item")
    }
}
