import SwiftUI
@testable import SkywaveSDR

@MainActor private final class SampleRemote: RemoteSetupStatus {
    let enabled: Bool
    let connectedPhones: [IPhoneRemoteServer.ConnectedPhone]
    var status: String { enabled ? "Available on the local network" : "Remote access is off" }
    var pairingKey: String { preconditionFailure("The pairing key should stay hidden") }
    func resetPairing() { preconditionFailure("A layout switch must not reset pairing") }
    func setEnabled(_ value: Bool) { preconditionFailure("Unexpected change to the Mac listener") }

    init(enabled: Bool) {
        self.enabled = enabled
        connectedPhones = enabled ? [.init(id: UUID(), name: "Studio iPhone", bytesPerSecond: 76_800)] : []
    }
}

@MainActor func checkSettingsAndHelp() async throws {
    let prefs = Fixtures.prefs
    prefs.set(227.0, forKey: StudioPreference.width)
    prefs.set("bottom", forKey: StudioDock.preferenceKey)
    for saved in [false, true] {
        var reads = 0
        let store = SongIdentificationStore(loadKey: { reads += 1; return saved ? "fixture" : nil },
                                            observeLifecycle: false)
        let before = reads
        try await render(SkywaveSettingsView(store: store), saved ? "settings-key" : "settings",
                         width: saved ? 510 : 600, height: 920, compare: true, rootWindow: true)
        guard store.hasOpenAIKey == saved, reads == before + 1,
              prefs.double(forKey: StudioPreference.width) == 227,
              prefs.string(forKey: StudioDock.preferenceKey) == "bottom" else {
            throw RadioError.message("Appearance changed settings or reloaded credentials")
        }
        let server = SampleRemote(enabled: saved)
        try await render(IPhoneRemoteView(remote: server), saved ? "remote-connected" : "remote-off",
                         width: 580, height: 745, compare: true, rootWindow: true)
    }

    let catalog = SkywaveHelpCatalog.bundled
    guard catalog.errors.isEmpty, catalog.articles.count == SkywaveHelpTopic.allCases.count,
          ClassifierExamples.bundled != nil else { throw RadioError.message("Missing offline Help resources") }
    let first = HelpPage(topic: .start)
    let reader = HelpReader(first)
    try await render(SkywaveHelpGuide(reader: reader), "help", width: 886, height: 730,
                     compare: true, rootWindow: true)
    reader.visit(.init(topic: .waterfall))
    reader.query = "waterfall"
    try await render(SkywaveHelpGuide(reader: reader), "help-search", width: 780, height: 650,
                     compare: true, rootWindow: true)
    guard reader.query == "waterfall", !catalog.search(reader.query).isEmpty,
          reader.page.topic == .waterfall, reader.back == [first] else {
        throw RadioError.message("Help lost its search query or history")
    }
    reader.visit(.init(topic: .classifier))
    try await render(SkywaveHelpGuide(reader: reader), "help-classifier", width: 990, height: 820,
                     compare: true, rootWindow: true)
    reader.move(backward: true)
    guard reader.page.topic == .waterfall, reader.forward.last?.topic == .classifier else {
        throw RadioError.message("Help navigation changed during layout comparison")
    }
    let context = HelpContext(id: .squelch, status: "94.900 MHz · Broadcast FM")
    try await render(QuickHelp(context: context, close: { preconditionFailure("Help unexpectedly dismissed") })
        .frame(width: 492, height: 520), "help-quick", width: 492, height: 520, compare: true)
    try await render(SignalControlsHelpView(), "signal-help", width: 640, height: 680, compare: true)
    for (query, name) in [("", "credits"), ("Core ML", "credits-search"), ("Nothing matching 12345", "credits-empty")] {
        try await render(RadioSoftwareCreditsView(query: query), name, width: 840, height: 720,
                         compare: true, rootWindow: true)
    }
    print("PASS  Offline Help, credential state, hidden pairing key and Mac appearance preferences")
}
