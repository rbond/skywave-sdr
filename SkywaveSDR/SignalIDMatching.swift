import Foundation
import SwiftUI

struct SignalPrintIndex: Sendable {
    static let cacheFolder = URL.cachesDirectory.appending(path: "Skywave SDR/Signal Fingerprints/v2")
    var audio = [String: SignalAudioPrint]()
    var images = [String: SignalWaterfallPrint]()
    var skipped = 0
    var reused = 0
    var cacheError = false

    private struct Cached: Codable {
        let modified: Date
        let bytes: Int
        let audio: SignalAudioPrint?
        let image: SignalWaterfallPrint?
    }

    // One atomic cache file per media revision. Cancellation never throws away completed work.
    static func build(files: [String: URL], pictures: Set<String>, cache: URL, force: Bool = false, cachedOnly: Bool = false,
                      progress: @Sendable (Int) async -> Void) async throws -> Self {
        var result = Self()
        do { try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true) }
        catch { result.cacheError = true }
        for (n, name) in files.keys.sorted().enumerated() {
            try Task.checkCancellation()
            guard let file = files[name] else { continue }
            let isImage = pictures.contains(name)
            let path = cache.appendingPathComponent(file.lastPathComponent + ".plist")
            let url = URL(fileURLWithPath: file.path)
            guard let attributes = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let date = attributes.contentModificationDate, let size = attributes.fileSize, size > 0
            else { result.skipped += 1; continue }
            let item: Cached
            if !force, let data = try? Data(contentsOf: path),
               let stored = try? PropertyListDecoder().decode(Cached.self, from: data),
               stored.modified == date, stored.bytes == size, (isImage ? stored.image != nil : stored.audio != nil) {
                item = stored
                result.reused += 1
            } else {
                if cachedOnly { result.skipped += 1; continue }
                item = autoreleasepool {
                    Cached(modified: date, bytes: size,
                        audio: isImage ? nil : try? SignalAudioPrint.reference(url),
                        image: isImage ? SignalWaterfallPrint.reference(url) : nil)
                }
                try Task.checkCancellation()
                if item.audio != nil || item.image != nil {
                    do { try PropertyListEncoder().encode(item).write(to: path, options: .atomic) }
                    catch { result.cacheError = true }
                }
            }
            if let audio = item.audio { result.audio[name] = audio }
            else if let image = item.image { result.images[name] = image }
            else { result.skipped += 1 }
            if n.isMultiple(of: 12) || n + 1 == files.count { await progress(n + 1) }
        }
        return result
    }

    func compare(_ media: SignalDiscoveryMedia) async throws -> [String: Double] {
        var matches = [String: Double]()
        if !audio.isEmpty, let query = media.clip.flatMap(SignalAudioPrint.preview) {
            for (name, reference) in audio {
                try Task.checkCancellation()
                matches[name] = query.similarity(reference)
            }
        }
        if !images.isEmpty, let query = SignalWaterfallPrint(rows: media.rows) {
            for (name, reference) in images {
                try Task.checkCancellation()
                matches[name] = query.similarity(reference)
            }
        }
        return matches
    }
}

struct SignalCandidate: Identifiable {
    let entry: SignalReference
    var score = 0
    var reasons = [String]()
    var id: String { entry.id }
    var strength: String {
        if entry.unidentified { return "Similar report" }
        return score >= 75 ? "Strong" : score >= 36 ? "Possible" : "Weak"
    }

    static func ranked(_ entries: [SignalReference], target: SignalObservation, measurements m: SignalMeasurements,
                       similarities: [String: Double]) -> [Self] {
        let hz = target.matchingFrequency(m)
        let ranked = entries.compactMap { entry -> Self? in
            var (score, reasons) = entry.rank(at: hz, mode: target.mode, width: m.width, period: m.period,
                spacing: m.toneSpacing, audioOnly: target.recording != nil, gaps: m.dropped > 0)
            let audio = entry.audio.flatMap { similarities[$0] } ?? 0
            let visual = entry.picture.flatMap { similarities[$0] } ?? 0
            // Image-only evidence is deliberately weak. Shared shapes and a matching
            // tone do not establish the signal's identity, transmitter or activity.
            if audio >= 0.74 {
                score += Int((18 + (audio - 0.74) * 150).rounded())
                reasons.insert("Audio similarity \(Int((audio * 100).rounded()))%", at: 0)
            }
            if visual >= 0.84 {
                score += Int((12 + (visual - 0.84) * 100).rounded())
                reasons.insert("Waterfall similarity \(Int((visual * 100).rounded()))%", at: 0)
            }
            guard score >= 12 else { return nil }
            if target.recording?.referenceID == entry.id {
                reasons.insert("Original library sample", at: 0)
                score = min(score, 60)
            }
            if entry.unidentified {
                reasons.append("Unidentified comparison only")
                score = min(score, 35)
            }
            return Self(entry: entry, score: min(100, score), reasons: reasons)
        }
        return ranked.sorted { $0.score == $1.score ? $0.entry.name < $1.entry.name : $0.score > $1.score }
    }
}

@MainActor final class SignalMatcher: ObservableObject {
    @Published private(set) var index = SignalPrintIndex()
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    @Published private(set) var revision = 0
    @Published private(set) var similarities = [String: Double]()
    @Published private(set) var comparing = false
    @Published private(set) var indexing = false
    @Published private(set) var paused = false
    private var build: Task<Void, Never>?
    private var version = UUID()
    private var matchedID: UUID?
    let cache: URL
    init(cache: URL = SignalPrintIndex.cacheFolder) {
        self.cache = cache
    }

    func update(_ library: SignalIDBrowser, force: Bool = false) {
        stop()
        paused = false
        let token = version, cache = cache
        let files = library.inventory.files
        let pictures = Set(library.images.keys)
        total = files.count
        completed = 0
        indexing = true
        build = Task(priority: .utility) { [weak self] in
            do {
                let next = try await SignalPrintIndex.build(files: files, pictures: pictures, cache: cache, force: force) { [weak self] count in
                    await self?.progress(count, token: token)
                }
                guard let self, version == token else { return }
                index = next
                indexing = false
                revision += 1
            } catch { /* Cancelled by a replacement index, Pause or window dismissal. */ }
        }
    }

    private func progress(_ count: Int, token: UUID) {
        if token == version { completed = count }
    }

    func stop() {
        version = UUID()
        build?.cancel()
        build = nil
        paused = indexing
        indexing = false
    }

    func compare(_ desk: SignalIDDesk) async {
        matchedID = nil
        similarities = [:]
        comparing = false
        guard let target = desk.observation, !desk.analyzing, !desk.finishing, !desk.loading else { return }
        let media = SignalDiscoveryMedia(target: target, measurements: desk.measurements, clip: desk.clip)
        comparing = true
        let current = revision
        let result = try? await index.compare(media)
        guard !Task.isCancelled, current == revision, target.id == desk.observation?.id else { return }
        matchedID = target.id
        similarities = result ?? [:]
        comparing = false
    }

    func scores(for target: SignalObservation) -> [String: Double] {
        matchedID == target.id ? similarities : [:]
    }
}

struct SignalIndexView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var matcher: SignalMatcher
    @ObservedObject var library: SignalIDBrowser

    private var indexHelp: String? {
        if matcher.indexing { return "Skywave is indexing local files. You can pause and reuse completed work later." }
        if library.updatingOffline { return "Wait for the library download to finish or pause it before rebuilding fingerprints." }
        if library.inventory.files.isEmpty { return "No reference files are saved yet. Load an image or sample while online." }
        if matcher.paused { return "Indexing is paused. Choose Resume indexing to include remaining files." }
        if matcher.index.skipped > 0 { return "Some saved files could not be indexed. You can still compare them manually if they open." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if studio {
                    StudioToolHeading(title: "Local fingerprints", symbol: "waveform.badge.magnifyingglass")
                } else {
                    Label("Local fingerprints", systemImage: "waveform").font(.headline)
                }
                Spacer()
                SkywaveHelpButton(.idFingerprints, status: indexHelp)
            }
            let audio = matcher.index.audio.count == 1 ? "1 recording" : "\(matcher.index.audio.count) recordings"
            let images = matcher.index.images.count == 1 ? "1 waterfall" : "\(matcher.index.images.count) waterfalls"
            if studio {
                HStack {
                    Label(audio, systemImage: "waveform")
                    Spacer()
                    Label(images, systemImage: "photo")
                }
                .font(.callout.weight(.medium).monospacedDigit())
                .foregroundStyle(StudioDeskColors.highlight).studioToolPanel(studio)
            } else {
                Text("\(audio) · \(images)")
                    .monospacedDigit()
            }
            Text("Skywave compares the first 10 seconds of capture audio with up to 45 seconds per downloaded reference. Waterfall matching uses trace shape and timing. Similarity is a clue, not an identification.")
                .foregroundStyle(.secondary)
            if matcher.indexing {
                ProgressView(value: Double(matcher.completed), total: Double(max(1, matcher.total)))
                Button("Pause indexing") { matcher.stop() }
            } else {
                if matcher.index.skipped > 0 {
                    Text("\(matcher.index.skipped) files skipped because of format, duration or low contrast.")
                }
                if matcher.index.cacheError {
                    Text("Couldn’t save the index cache. Comparisons are available for this session.").foregroundStyle(.orange)
                }
                if library.inventory.files.isEmpty {
                    Text("Load a sample or download the library to enable comparisons.")
                } else {
                    Button(matcher.paused ? "Resume indexing" : "Rebuild fingerprints") {
                        matcher.update(library, force: !matcher.paused)
                    }.disabled(library.updatingOffline)
                }
            }
            Text("Indexing runs on this Mac and uses only local files.").font(.caption)
        }.padding(16).frame(width: studio ? 358 : 330).fixedSize(horizontal: false, vertical: true)
            .studioDetailCanvas(studio)
    }
}
