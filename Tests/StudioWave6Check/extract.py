"""Exercise production phone content on a Mac host. UIKit chrome is tested by the iOS build."""
from pathlib import Path
import re
import sys

out = Path(sys.argv[1])
phone = Path("SkywaveRemote")
shared = Path("Shared")


def export(name, text):
    # Keep SwiftUI layout and actions intact. AppKit supplies controls, keyboard and sheet chrome.
    text = re.sub(r'\.navigationBarTitleDisplayMode\([^)]*\)|\.keyboardType\(\.\w+\)|\.textInputAutocapitalization\(\.\w+\)', '', text)
    text = re.sub(r'^ *\.presentation(?:ContentInteraction|Detents|DragIndicator).*\n', '', text, flags=re.M)
    text = text.replace("placement: .keyboard", "placement: .automatic")
    text = text.replace("#if os(iOS)", "#if os(macOS)").replace("#elseif os(iOS)", "#elseif os(macOS)")
    (out / (name + ".swift")).write_text("import SwiftUI\n@testable import SkywaveSDR\n" + text)


style = (shared / "StudioDetailStyle.swift").read_text()
style = style[style.index("extension View {"):]
style = style.replace("#if os(macOS) || os(iOS)", "#if os(iOS)").replace("#if os(macOS)", "#if false")
start = style.index("        Color(uiColor:")
end = style.index("\n    }", start)
style = style[:start] + """        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })""" + style[end:]
export("Detail", style)
appearance = (phone / "PhoneAppearance.swift").read_text()
export("Appearance", appearance[:appearance.index("/// Keep the TabView")] + appearance[appearance.index("struct PhoneAppearanceView:"):])
for name in ["PhoneLive", "LiveReceiverDesk", "LiveRadioSheets", "LiveSpectrum",
             "LiveAudioDiagnostics", "RemoteAudioDiagnostics",
             "LiveDigitalGlobe", "PhoneLiveSatellite", "LiveAPRSMap"]:
    export(name, (phone / (name + ".swift")).read_text())
radtel = (phone / "RadtelPhoneAPRSView.swift").read_text()
export("APRSSource", radtel[radtel.index("enum PhoneAPRSSource:"):radtel.index("@MainActor struct RadtelPhoneRadioSetupView:")])

root = (phone / "RemoteRootView.swift").read_text()
connection = root[root.index("    private func pairingView"):root.index("private struct RemoteRadioView:")]
export("Connection", r'''
struct PhoneConnectionFixture: View {
    @ObservedObject var client: RemoteClient
    @State private var pairingMac: RemoteMac?
    @State private var pairingKey = ""
    @State private var phoneName = "Studio iPhone"
    var pair = false
    var body: some View {
        if pair { pairingView(client.macs[0]) }
        else { connectionView.studioDetailPage("Connection", symbol: "desktopcomputer", subtitle: "Connect on your local network") }
    }
''' + connection)
export("Radio", root[root.index("private struct RemoteRadioView:"):].replace("private struct RemoteRadioView:", "struct RemoteRadioView:"))
guides = (shared / "RadioSetupGuideView.swift").read_text()
export("Guides", guides[:guides.index("enum RadioSetupRadio:")] + guides[guides.index("struct RadioSetupRadioView:"):])
for name in ["APRSSymbolReferenceView", "APRSMessageLibraryViews", "RadioDiagnosticsView"]:
    export(name, (shared / (name + ".swift")).read_text().replace("#if os(macOS)", "#if false"))
export("Help", (shared / "SignalControlsHelpView.swift").read_text().replace("#if os(macOS)", "#if false"))
export("Equalizer", (shared / "PlaybackEqualizerView.swift").read_text().replace("#if os(macOS)", "#if false"))
widget = (phone / "SatelliteWidgetPublisher.swift").read_text()
export("Widget", widget[widget.index("struct SatelliteWidgetHelpView:"):].replace(
    "@ObservedObject private var publisher = SatelliteWidgetPublisher.shared", "private let publisher = SamplePublisher()"))

spec = (phone / "RemoteSpectrumView.swift").read_text()
export("Spectrum", spec[:spec.index("struct RemoteSpectrumView:")] + spec[spec.index("struct RemoteSpectrumDisplay:"):])
digital = (phone / "RemoteDigitalView.swift").read_text()
digital = digital[digital.index("struct RemoteDigitalContent:"):]
# No live map tile requests from the offline test.
start = digital.index("Map(position: $camera")
end = digital.index(".frame(height: 260)", start)
digital = digital[:start] + 'Label("Map offline", systemImage: "map").frame(maxWidth: .infinity)' + digital[end:]
export("Digital", "import MapKit\n" + digital)
export("DigitalModel", (phone / "RemoteDigitalModel.swift").read_text())
for name in ["RemoteSignalControlsView", "RemoteSongIdentificationView"]:
    export(name, (phone / (name + ".swift")).read_text())

# The test module also imports the Mac application's extension on View.
# Name the extracted iOS implementations separately so Swift selects them.
for path in out.glob("*.swift"):
    text = path.read_text().replace("studioDetail", "phoneTestDetail")
    text = re.sub(r'#if (true|os\(macOS\))\s+#endif', '', text)
    path.write_text(text)
