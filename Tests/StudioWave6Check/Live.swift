import SwiftUI
import MapKit
@testable import SkywaveSDR

extension View {
    func withHeader(_ client: RemoteClient) -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            PhoneLiveHeader(client: client, connect: { preconditionFailure("Unexpected connection") }) {
                Text("Appearance")
            }
        }
    }
}

@MainActor func checkLiveDesk(client: RemoteClient, radio: RemoteRadioStatus, desk: LiveReceiverDesk) async throws {
    precondition(PhoneLayout.live.scheme(.light) == .dark && PhoneLayout.studio.scheme(.light) == .light)
    precondition(PhoneLayout.classic.scheme(.dark) == nil)
    var draft = LiveTuningDraft(radio)
    draft.press("Delete")
    precondition(draft.text == "94.90")
    draft = LiveTuningDraft(radio)
    for key in ["9", "9", ".", ".", "7", "0", "0", "0", "0", "1", "9"] { draft.press(key) }
    precondition(draft.frequency(for: radio) == 99_700_001)
    precondition(client.radio?.frequency == 94_900_000)
    var changed = radio
    changed.selectedReceiverID = "sdr:other"
    precondition(draft.frequency(for: changed) == nil)
    changed = radio
    changed.canControl = false
    precondition(draft.frequency(for: changed) == nil && changed.liveStep(1) == nil)
    draft.press("Clear")
    draft.press("9")
    precondition(draft.frequency(for: radio) == nil)
    precondition(radio.liveStep(-1) == 94_700_000 && radio.liveStep(1) == 95_100_000)
    changed = radio
    changed.frequency = changed.maximumFrequency
    precondition(changed.liveStep(1) == nil)
    func demand(_ tab: Int, live: Bool = true, direct: Bool = false, status: RemoteRadioStatus? = nil) -> PhoneSpectrumDemand {
        PhoneSpectrumDemand(tab: tab, live: live, direct: direct, radio: status ?? radio, palette: .ocean)
    }
    precondition(demand(1).visible && demand(1).preview && !demand(2).preview && demand(2).visible)
    precondition(!demand(1, live: false).visible && demand(2, live: false).visible)
    precondition(!demand(1, direct: true).visible && !demand(3).visible && !demand(4).visible && !demand(5).visible)
    changed.listeningBand = 0
    precondition(!demand(1, status: changed).visible && !demand(2, status: changed).visible)
    precondition(draft.frequency(for: changed) == nil)

    let model = client.spectrum
    model.configure(palette: .ocean, previewOnly: true)
    for row in 0..<160 {
        var levels = Data()
        for bin in 0..<512 {
            let level = 60 + (bin * bin + row * 13 + row * bin) % 24
            let offset = [61, 95, 189, 256, 360, 451].map { abs($0 - bin) }.min()!
            levels.append(UInt8(level + max(0, 127 - 17 * offset)))
        }
        model.accept(RemoteSpectrumFrame(frequency: radio.frequency, mode: radio.mode, sequence: row,
                                         lowerHz: 89_900_000, upperHz: 99_900_000, levels: levels))
    }
    precondition(model.frame?.sequence == 159 && model.waterfall == nil)
    try await capturePhone(desk.withHeader(client), "radio", liveOnly: true)
    try await capturePhone(desk.withHeader(client), "radio-small", height: 680, liveOnly: true, width: 320)
    try await capturePhone(desk.withHeader(client).environment(\.dynamicTypeSize, .accessibility1), "radio-large", height: 1240, liveOnly: true)
    try await capturePhone(LiveTuneSheet(radio: radio) { _ in preconditionFailure("Unexpected commit") },
                           "tune", height: 560, liveOnly: true)
    model.configure(palette: .ocean, previewOnly: false)
    guard let image = model.waterfall, let frame = model.frame else { throw RadioError.message("Lost history on tab switch") }
    precondition(image.width == 512 && image.height == 160 && frame.sequence == 159)
    let scope = LiveReceiverDesk(client: client, spectrum: true) { _ in preconditionFailure("Unexpected route") }
    try await capturePhone(scope.withHeader(client), "spectrum", liveOnly: true)
    try checkAudioReadings()
    client.listening = true
    client.audioSample = RemoteAudioDiagnostics(rate: 48_000, channelCount: 2,
        level: .init(peak: 0.31, held: 0.71, clipped: false),
        rightLevel: .init(peak: 0.16, held: 0.55, clipped: false),
        quality: .stable, bufferedMS: 343, scheduled: 3749, missing: 0, lastArrivalMS: 6,
        packetAgeMS: 21, delayMS: 377, output: "iPhone Speaker")
    try await capturePhone(scope.withHeader(client), "spectrum-listening", liveOnly: true)
    try await capturePhone(desk.withHeader(client), "audio-diagnostics", height: 1260,
                           liveOnly: true, diagnosticsExpanded: true)
    client.audioSample.rate = 44_100
    client.audioSample.rightLevel = .init(peak: 0.9, held: 1, clipped: true)
    client.audioSample.quality = .unsteady
    client.audioSample.gaps = 1
    client.audioSample.longestGapMS = 68
    client.audioSample.missing = 2
    let panel = LiveAudioDiagnostics(client: client, inSheet: true).livePanel().padding(12)
    try await capturePhone(panel, "audio-clip", height: 620, liveOnly: true, width: 320)
    client.audioSample = RemoteAudioDiagnostics(rate: 48_000, level: .init(peak: 0, held: 0, clipped: false),
        quality: .stable, bufferedMS: 338, scheduled: 900, lastArrivalMS: 8, delayMS: 350, output: "iPhone Speaker")
    try await capturePhone(panel, "audio-mono", height: 510, liveOnly: true)
    try await capturePhone(panel.environment(\.dynamicTypeSize, .accessibility1), "audio-large",
                           height: 1370, liveOnly: true)
    client.audioSample = RemoteAudioDiagnostics()
    client.listening = false
    let window = LiveSpectrumWindow(frame: frame, zoom: 4)
    precondition(window.bins == 192..<320 && window.frequency(at: 0.5) == radio.frequency)
    precondition(window.frequency(at: -0.1) == nil && window.frequency(at: .nan) == nil)
    let shifted = RemoteSpectrumFrame(frequency: 90_200_000, mode: frame.mode, sequence: 160,
                                      lowerHz: frame.lowerHz, upperHz: frame.upperHz, levels: frame.levels)
    precondition(radio.matchesSpectrum(frame) && !radio.matchesSpectrum(shifted))
    changed = radio
    changed.mode = "HD Radio / IBOC"
    precondition(!changed.matchesSpectrum(frame))
    let edge = LiveSpectrumWindow(frame: shifted, zoom: 2)
    precondition(edge.bins == 0..<256 && edge.frequency(at: 0) == 89_900_000 && edge.frequency(at: 1) == 94_900_000)
    model.configure(palette: .ember, previewOnly: false)
    precondition(model.waterfall !== image && model.frame?.sequence == 159)
    model.clear()
    precondition(model.waterfall == nil && model.frame == nil)
    print("PASS  Live tuning draft, receiver guards, preview demand, zoom geometry and waterfall handoff")
}

@MainActor func checkLiveAPRS(_ station: RemoteAPRSStation, position: APRSPosition) async throws {
    let report = LiveAPRSReport(station)
    precondition(report.id == station.id && report.positionAt == station.positionAt && report.input == station.positionReceivedVia)
    precondition(report.kind == "Mobile" && report.utc.count == 8)
    let view = LiveAPRSMap(source: "Kenwood", connected: true, access: "Receive only", reports: [report],
        submitted: nil, throughMac: true, targets: [.init(id: station.id, position: position)],
        navigation: .constant(APRSMapNavigation()), camera: .constant(.automatic), selected: .constant(station.id),
        visibleRegion: nil, tools: {}, stations: {}, packets: {}, inspect: { _ in }) {
            Label("Offline test map", systemImage: "map").frame(maxWidth: .infinity)
        }
    try await capturePhone(view.padding(14), "aprs-map", liveOnly: true)
}
