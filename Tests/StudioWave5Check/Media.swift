import AppKit
import SwiftUI
#if !SKYWAVE_WITHOUT_ATSC
import AVKit
#endif
@testable import SkywaveSDR

@MainActor func checkMedia(_ session: RadioSession, _ root: URL) async throws {
    try await checkSongIdentification()
    try await checkAircraftInboxes(session, root)
    try await checkHFReception(root)
    #if !SKYWAVE_WITHOUT_ATSC
    try await checkBroadcastTV(session)
    #endif
}

private final class SampleRecognizer: SongRecognizing {
    let match: SongMatch?
    init(match: SongMatch? = nil) { self.match = match }
    func start(requestID: UUID, completion: @escaping @Sendable (UUID, Result<SongMatch, SongRecognitionError>) -> Void) {
        if let match { completion(requestID, .success(match)) }
    }
    func append(samples: [Float], sampleRate: Int, requestID: UUID) {}
    func cancel(requestID: UUID) {}
}

private struct SampleSongDetails: SongDetailsProviding {
    func details(for match: SongMatch, key: String) async throws -> String {
        "This offline example pairs a guitar melody with a piano accompaniment."
    }
}

@MainActor private func checkSongIdentification() async throws {
    let radio = ToolRadio([])
    let source = SongSourceContext(receiverID: "song-demo", receiverName: "SDRplay RSP2pro · Simulated",
                                   frequency: 94_900_000, mode: ReceiverMode.broadcastFM.rawValue)
    let check = Fixtures.checkFrame
    defer { Fixtures.checkFrame = check }
    for matching in [false, true] {
        let match = matching ? SongMatch(title: "Summer Skies", artist: "The Sample Band", genres: ["Country"]) : nil
        let store = SongIdentificationStore(recognizer: SampleRecognizer(match: match), detailsClient: SampleSongDetails(),
                                            loadKey: { "offline" }, observeLifecycle: false)
        store.bindSource { SongListeningTarget(radio: radio, source: source) }
        defer { store.unbindSource() }
        if !matching {
            try await render(SongIdentificationView(store: store), "song",
                             width: 390, height: 640, compare: true, rootWindow: true)
        }
        store.identify()
        if matching {
            for _ in 0..<50 where store.result == nil { try await Task.sleep(for: .milliseconds(10)) }
            store.requestDetails()
            for _ in 0..<50 where store.details == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        let request = store.result?.requestID
        Fixtures.checkFrame = {
            try check()
            guard store.source == source, store.phase == (matching ? .matched : .listening),
                  !matching || (request != nil && store.result?.requestID == request && store.details != nil) else {
                throw RadioError.message("Appearance switch reset identification, song details or the receiver source")
            }
        }
        try await render(SongIdentificationView(store: store, showingDetails: matching),
                         matching ? "song-details" : "song-listening", width: 390, height: matching ? 760 : 640,
                         compare: true, rootWindow: true)
        Fixtures.checkFrame = check
    }
}

@MainActor private func checkAircraftInboxes(_ session: RadioSession, _ root: URL) async throws {
    for mode in [AviationDataMode.datalink, .acars] {
        let acars = mode == .acars
        let path = root.appendingPathComponent(acars ? "ACARS Inbox.json" : "VDL Inbox.json")
        let messages = (0..<4).map { index in
            VDLMessage(timestamp: Date(timeIntervalSince1970: 1_760_000_400 - Double(index * 90)),
                       frequency: acars ? 131.550 : 136.975, aircraft: "", flight: "EX00\(42 + index)",
                       tail: "N12\(index)EX", kind: acars ? "ACARS H1" : "Route report",
                       body: acars ? "EXAMPLE POSITION REPORT" : "KJFK → KBOS", source: "Imported")
        }
        try JSONEncoder().encode(messages).write(to: path)
        try await render(VDLInboxView(session: session, mode: mode, archiveDirectory: root, guideExpanded: true),
                         acars ? "acars-inbox" : "vdl-inbox", width: 960, height: 680, compare: true, rootWindow: true)
        let saved = try JSONDecoder().decode([VDLMessage].self, from: Data(contentsOf: path))
        guard saved.map(\.id) == messages.map(\.id), session.externalReceiver(for: mode.name) == nil else {
            throw RadioError.message("Aircraft inbox changed its messages or acquired a receiver")
        }
    }
}

@MainActor private func checkHFReception(_ root: URL) async throws {
    let directory = try HFAviationDirectory.load()
    guard let channel = directory.channels(region: "NAT", network: "NAT B").first(where: { $0.frequency == 8_864_000 }) else {
        throw RadioError.message("Missing the bundled North Atlantic channel")
    }
    let device = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay RSP2pro · Simulated",
                             family: .sdrplay, identity: "hf-demo")
    let radio = ToolRadio([device])
    let prefs = Fixtures.prefs
    prefs.set(DigitalReceiverSource.sdr.rawValue, forKey: "HFAviationSource")
    prefs.set("NAT", forKey: "HFAviationRegion")
    prefs.set("", forKey: "HFAviationService")
    let serial = APRSSerialInput(discover: { [] }, connect: { _,_,_ in throw RadioError.message("Unexpected USB request") })
    let session = RadioSession(radio: radio, preferences: prefs, pinDatabaseURL: root.appendingPathComponent("hf-pins.sqlite"),
        transmissionFolder: root.appendingPathComponent("hf-clips"), backgroundRadio: ToolRadio([device]),
        kenwoodRemoteAPRS: KenwoodRemoteAPRS(serial: serial,
            inbox: APRSMessageInbox(historyURL: nil, preferences: prefs, preferenceKey: "hf.usb"), preferences: prefs))
    session.updateReceiverSelection([device])
    session.selectReceiver(device.id)
    guard session.startHFAviation(frequency: channel.frequency, station: channel.title, receiverID: device.id, antenna: .a) else {
        throw RadioError.message("Unable to start the simulated HF receiver")
    }
    let check = Fixtures.checkFrame, discoveries = Fixtures.discoveryCount
    defer {
        session.stopHFAviation()
        Fixtures.checkFrame = check
        Fixtures.discoveryCount = discoveries
    }
    for _ in 0..<50 where radio.frequency != channel.frequency || !radio.running {
        try await Task.sleep(for: .milliseconds(40))
    }
    let epoch = radio.epoch
    Fixtures.discoveryCount = { radio.discoveries }
    Fixtures.checkFrame = {
        try check()
        guard session.assignedReceiver(for: .hfAviation) == device, radio.running, radio.epoch == epoch,
              radio.frequency == channel.frequency, !serial.isRunning else {
            throw RadioError.message("The HF receiver was interrupted or retuned during an appearance change")
        }
    }
    try await render(ReceiverSquelchPanel(session: session, device: device, mode: .aviationHF),
                     "hf-squelch", width: 340, height: 210, compare: true)
    try await render(HFAviationView(session: session, selectedID: channel.id), "hf-aviation",
                     width: 1180, height: 1160, compare: true, rootWindow: true)
    for _ in 0..<50 where session.scanning { try await Task.sleep(for: .milliseconds(40)) }
    guard !radio.running, !session.scanning else {
        throw RadioError.message("Closing the HF window did not release its simulated receiver")
    }
}

#if !SKYWAVE_WITHOUT_ATSC
@MainActor private func checkBroadcastTV(_ session: RadioSession) async throws {
    try await render(BroadcastTVView(session: session), "broadcast-tv",
                     width: 1040, height: 650, compare: true, rootWindow: true)
    let channels = [23, 34].map { number in
        BroadcastTVChannel(number: number, programs: [1, 2].map { id in
            BroadcastTVProgram(program_id: id, tags: .init(service_name: "Example TV \(number).\(id)"),
                               streams: [.init(codec_type: "video")])
        })
    }
    try await render(BroadcastTVView(session: session, scanResults: channels), "broadcast-tv-scan",
                     width: 1040, height: 650, compare: true, rootWindow: true)

    // Exercise the same player container as the TV window with an in-memory,
    // silent item. No capture device or streaming server is needed.
    let item = AVPlayerItem(asset: AVMutableComposition())
    let player = AVQueuePlayer(items: [item])
    let host = NSHostingView(rootView: BroadcastTVScreen(player: player).studioToolWindow()
        .defaultAppStorage(Fixtures.prefs))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                          styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.contentView = host
    window.orderFront(nil)
    defer { window.contentView = nil; window.close() }
    func findPlayer(_ view: NSView) -> AVPlayerView? {
        if let playerView = view as? AVPlayerView { return playerView }
        for child in view.subviews {
            if let found = findPlayer(child) { return found }
        }
        return nil
    }
    var original: AVPlayerView?
    for layout in ["classic", "studio", "classic"] {
        Fixtures.prefs.set(layout, forKey: ReceiverDeskLayout.preferenceKey)
        try await Task.sleep(for: .milliseconds(180))
        host.layoutSubtreeIfNeeded()
        guard let view = findPlayer(host), original == nil || original === view, view.player === player,
              player.currentItem === item,
              view.showsFullScreenToggleButton, view.allowsPictureInPicturePlayback else {
            throw RadioError.message("Layout switch replaced AVKit or lost the player controls")
        }
        original = view
    }
    print("PASS  AVKit kept the same player, fullscreen and picture-in-picture controls")
}
#endif
