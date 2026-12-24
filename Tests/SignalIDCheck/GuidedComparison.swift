import ImageIO
import SwiftUI
@testable import SkywaveSDR

@MainActor func checkGuidedComparison() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = SignalLibrary(folder: folder, fetch: { _, _ in
        preconditionFailure("Reviewing a training sample must not fetch media")
    })
    let build = ProcessInfo.processInfo.environment["SKYWAVE_SIGNAL_BUILD"] ?? ".build/SignalID-Mac"
    let bundle = Bundle(url: URL(fileURLWithPath: build).appendingPathComponent("Build/Products/Debug/SkywaveSDR.app"))!
    func load(_ family: String) async -> [GuidedExample] {
        await GuidedExample.load(family: family, library: library, bundle: bundle)
    }
    for family in SignalClassifier.families {
        let choices = await load(family == "Other" ? SignalModelEvaluation.controlLabel : family)
        guard choices.count == 1, case .synthetic(let example) = choices[0], example.family == family else {
            preconditionFailure("A fresh installation needs a clearly identified demonstration for \(family)")
        }
    }
    for invalid in ["Unknown", "Other", ""] {
        let unknown = await load(invalid)
        precondition(unknown.isEmpty)
    }

    func reference(_ name: String, _ picture: String, _ mode: String, _ modulation: String,
                   categories: [String] = ["Analogue"]) -> SignalReference {
        let source = URL(string: "https://www.sigidwiki.com/wiki")!.appendingPathComponent(name)
        return SignalReference(name: name, source: source, details: "", frequencies: [], widths: [],
                               modes: [mode], modulations: [modulation], categories: categories,
                               location: "", acf: "", picture: picture, audio: nil)
    }
    let am = reference("Amplitude Modulation (AM)", "AM.png", "AM", "AM")
    let ssb = reference("Single Sideband Voice", "SSB.png", "SSB", "AM")
    let rtty = reference("Radio Teletype (RTTY)", "RTTY.png", "USB", "FSK", categories: ["Digital"])
    let digitalFamilies = ["FSK", "FT4", "FT8", "WSPR", "MFSK"]
    for (name, modulation, expected) in [("FT8", "8FSK", "FT8"), ("FT4", "4GFSK", "FT4"),
                                         ("WSPR", "4FSK", "WSPR"), ("JT9", "9FSK", "MFSK")] {
        let entry = reference(name, "digital.png", "USB", modulation, categories: ["Digital"])
        precondition(digitalFamilies.filter { GuidedExample.matches(entry, family: $0) } == [expected])
    }
    let ambiguous = reference("Digital radio", "other.png", "NFM", "4FSK", categories: ["Digital"])
    precondition(!digitalFamilies.contains { GuidedExample.matches(ambiguous, family: $0) })
    for (family, name) in [("NFM", "NFM Voice"), ("WFM", "FM Broadcast Radio")] {
        let entry = reference(name, "voice.png", family, "FM")
        precondition(GuidedExample.matches(entry, family: family))
        precondition(!GuidedExample.matches(entry, family: family == "NFM" ? "WFM" : "NFM"))
    }
    let entries = [
        reference("Unresolved", "other.png", "AM", "AM", categories: ["UNID", "Analogue"]),
        reference("Interference", "noise.png", "AM", "AM", categories: ["Interfering", "Analogue"]),
        reference("Missing image", "missing.png", "AM", "AM"),
        reference("Damaged file", "damaged.png", "AM", "AM"),
        reference("Alternate", "other.png", "AM", "AM"),
        reference("Duplicate image", "other.png", "AM", "AM"),
        reference("Digital radio", "other.png", "NFM", "4FSK", categories: ["Digital"]),
        reference("FT8", "other.png", "USB", "8FSK", categories: ["Digital"]), am, ssb, rtty
    ]
    _ = try await library.install(SignalCatalog(updated: Date(), signals: entries))
    let damaged = try await library.fileURL("damaged.png")
    try Data("broken".utf8).write(to: damaged)
    let pixels = CGContext(data: nil, width: 1024, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    pixels.setFillColor(gray: 1, alpha: 1)
    pixels.fill(CGRect(x: 512, y: 0, width: 12, height: 128))
    let image = pixels.makeImage()!
    for name in ["AM.png", "SSB.png", "RTTY.png", "other.png", "noise.png"] {
        let file = try await library.fileURL(name)
        let destination = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        precondition(CGImageDestinationFinalize(destination))
    }
    let choices = await load("AM")
    precondition(choices.map(\.title) == [am.name, "Alternate", "Synthetic AM"])
    guard case .wiki(let reference, let thumb) = choices[0] else { preconditionFailure() }
    precondition(reference == am && thumb.width <= 900 && thumb.height > 6)
    let sideband = await load("USB")
    let fsk = await load("FSK")
    let ft8 = await load("FT8")
    let noise = await load(SignalModelEvaluation.controlLabel)
    let narrow = await load("NFM")
    precondition(sideband.map(\.title) == [ssb.name, "Synthetic SSB"])
    precondition(fsk.map(\.title) == [rtty.name, "Synthetic FSK"])
    precondition(ft8.map(\.title) == ["FT8", "Synthetic FT8"])
    precondition(noise.map(\.title) == ["Interference", "Synthetic control"])
    precondition(narrow.map(\.title) == ["Synthetic NFM"])
    print("PASS: offline guide comparisons, appropriate families, bounded previews and labeled synthetic fallback")
}
