import ImageIO
import SwiftUI

/// A visual aid for a family the listener has chosen to explore. Never derive
/// a verdict from the reference, the receiver's tuning mode or the model.
enum GuidedExample: Identifiable, Sendable {
    case wiki(SignalReference, CGImage)
    case synthetic(SignalClassifier.Benchmark.Example)

    var id: String {
        switch self {
        case .wiki(let reference, _): reference.id
        case .synthetic(let example): "synthetic-" + example.family
        }
    }

    var title: String {
        switch self {
        case .wiki(let reference, _): reference.name
        case .synthetic(let example): "Synthetic " + (example.family == "Other" ? "control" : example.family)
        }
    }

    private static let primary = [
        "AM": "Amplitude Modulation (AM)", "NFM": "NFM Voice", "WFM": "FM Broadcast Radio",
        "SSB": "Single Sideband Voice", "FSK": "Radio Teletype (RTTY)", "Carrier": "Unmodulated Carrier",
        "FT4": "FT4", "FT8": "FT8", "WSPR": "Weak Signal Propagation Reporter (WSPR)", "MFSK": "MFSK"
    ]

    // The guide lists the listening mode independently of the modulation.
    // RTTY can be heard with USB and SSB voice can have an AM modulation tag.
    // Neither is a suitable example of ordinary broadcast AM.
    static func matches(_ entry: SignalReference, family: String) -> Bool {
        guard !entry.unidentified, entry.picture != nil, SignalLibrary.valid(entry.source) else { return false }
        if entry.categories.contains("Interfering") { return family == "Other" }
        if primary.values.contains(entry.name) { return primary[family] == entry.name }
        // Tone count alone cannot identify a protocol. Prefer an explicit
        // name even if the catalog lists the receiver mode as USB.
        switch entry.name.uppercased() {
        case "FT4", "FT8", "WSPR": return entry.name.uppercased() == family
        case "MFSK16", "MFSK32", "JT9", "JT65": return family == "MFSK"
        default: break
        }
        let modes = Set(entry.modes.map { $0.uppercased() })
        let modulations = Set(entry.modulations.map { $0.uppercased() })
        switch family {
        case "FSK":
            // Generic FSK tags can include multitone signals.
            return ["SITOR-A", "SITOR-B"].contains(entry.name) ||
                (modulations.count == 1 && modulations.isSubset(of: ["2FSK", "2-FSK", "BFSK"]))
        case "Carrier":
            return modulations == ["UNMODULATED CARRIER"]
        case "AM", "NFM", "WFM", "SSB":
            guard entry.categories.contains("Analogue"), !entry.categories.contains("Digital") else { return false }
            if family == "SSB" {
                return !modes.isEmpty && modes.isSubset(of: ["SSB", "USB", "LSB"]) &&
                    (modulations == ["SSB"] || modulations == ["AM"])
            }
            return modes == [family] && modulations == [family == "AM" ? "AM" : "FM"]
        default: return false
        }
    }

    /// Use only the local index and hashed cache paths. SignalLibrary.media
    /// would silently initiate an online request when a file is missing.
    static func load(family: String, library: SignalLibrary, bundle: Bundle) async -> [Self] {
        guard let key = SignalModelEvaluation.canonicalLabel(family), !Task.isCancelled else { return [] }
        let entries = await library.load()?.signals ?? []
        var candidates = entries.filter { matches($0, family: key) }
        if let index = candidates.firstIndex(where: { $0.name == primary[key] }) {
            candidates.insert(candidates.remove(at: index), at: 0)
        }
        var results = [Self]()
        var pictures = Set<String>()
        for entry in candidates {
            guard !Task.isCancelled else { return [] }
            guard let name = entry.picture, pictures.insert(name).inserted,
                  !results.contains(where: { $0.id == entry.id }),
                  let file = try? await library.fileURL(name), let image = thumbnail(file) else { continue }
            results.append(.wiki(entry, image))
            if results.count == 4 { break }
        }
        // Keep a clearly labeled comparison available even on a fresh Mac or
        // for families with no suitable image in the offline guide.
        if !Task.isCancelled, let report = try? SignalClassifier.Benchmark.load(in: bundle),
           let example = report.examples.first(where: { $0.family == key }), (try? example.image()) != nil {
            results.append(.synthetic(example))
        }
        return results
    }

    private static func thumbnail(_ file: URL) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 900, kCGImageSourceCreateThumbnailWithTransform: true]
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink == false,
              let size = info.fileSize, (1...64_000_000).contains(size),
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              image.width >= 8, image.height >= 6 else { return nil }
        return image
    }
}

struct GuidedComparison: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let rows: [[Float]]
    let family: String
    var library: SignalLibrary = .shared
    var bundle: Bundle = .main

    @Environment(\.openWindow) private var openWindow
    @State private var choices = [GuidedExample]()
    @State private var selection = ""
    @State private var loadedFamily: String?
    @State private var enlarged = false

    private var current: GuidedExample? {
        loadedFamily == family ? choices.first { $0.id == selection } : nil
    }

    var body: some View {
        comparison(height: 106, large: false)
            .task(id: family) {
                loadedFamily = nil
                let result = await GuidedExample.load(family: family, library: library, bundle: bundle)
                guard !Task.isCancelled else { return }
                choices = result
                selection = result.first?.id ?? ""
                loadedFamily = family
            }
            .sheet(isPresented: $enlarged) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        if studio {
                            StudioToolHeading(title: "Compare waterfalls", symbol: "rectangle.split.2x1",
                                              subtitle: family)
                        } else {
                            Text("Compare waterfalls").font(.title2.bold())
                        }
                        Spacer()
                        Button("Done") { enlarged = false }.keyboardShortcut(.cancelAction)
                    }
                    comparison(height: 290, large: true)
                        .studioToolPanel(studio)
                }.frame(width: 800).padding(18)
                    .studioDetailCanvas(studio)
            }
    }

    private func comparison(height: CGFloat, large: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text("Your capture").bold().frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                HStack(spacing: 6) {
                    if let current, choices.count > 1 {
                        Text("Example").bold()
                        Picker("Comparison example", selection: $selection) {
                            ForEach(choices) { example in Text(example.title).tag(example.id) }
                        }.labelsHidden().controlSize(.small).help(current.title)
                    } else {
                        Text(current?.title ?? "Example").bold().lineLimit(1)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.font(.callout).frame(height: 22)
            HStack(spacing: 12) {
                Group {
                    if rows.isEmpty {
                        Text("No waterfall saved").font(.callout).foregroundStyle(.secondary)
                    } else {
                        WaterfallView(rows: rows, historyDepth: rows.count)
                            .accessibilityLabel("Your captured waterfall")
                    }
                }.frame(maxWidth: .infinity).frame(height: height)
                    .clipShape(RoundedRectangle(cornerRadius: studio ? 8 : 0))
                Group {
                    switch current {
                    case .wiki(let entry, let image):
                        Image(image, scale: 1, label: Text("Signal Identification Wiki example, " + entry.name))
                            .resizable().scaledToFit()
                    case .synthetic(let example):
                        WaterfallView(trainingPixels: example.pixels)
                            .accessibilityLabel("Synthetic example for " + family)
                    case nil:
                        if loadedFamily == family {
                            Text("No local example. Open Signal ID to check the library.")
                                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                }.frame(maxWidth: .infinity).frame(height: height)
                    .clipShape(RoundedRectangle(cornerRadius: studio ? 8 : 0))
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 10) {
                Group {
                    if choices.count == 1, case .synthetic = current {
                        Text("No matching local wiki image. Scales differ.")
                    } else {
                        Text("Compare shapes. Time and frequency scales differ.")
                    }
                }.foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if case .wiki(let entry, _) = current {
                    Link("SigIDWiki ↗", destination: entry.source)
                        .help("Open the source article on the Signal Identification Wiki")
                }
                Button("Signal ID") { openWindow(id: "signal-id") }
                    .help("Open Signal ID to browse references and download library images for offline use.")
                if !large {
                    Button("Enlarge", systemImage: "arrow.up.left.and.arrow.down.right") { enlarged = true }
                        .disabled(current == nil && rows.isEmpty)
                }
            }.font(.caption).controlSize(.small)
        }
    }
}
