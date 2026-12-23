import Foundation

private enum Failure: Error { case invalid(String) }
private func check(_ value: Bool, _ description: String) throws {
    if !value { throw Failure.invalid(description) }
}

@main struct Check {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = SignalLibrary(folder: directory)
        try await checkOfflineLibrary(at: directory.appendingPathComponent("transfer"))
        let fixture = Data(#"""
        {"query-continue-offset":500,"query":{"results":{
        "FT8":{"fulltext":"FT8","fullurl":"https://www.sigidwiki.com/wiki/FT8",
        "printouts":{"Frequencies":[14074000,7074000],"Mode":["USB"],"Bandwidth":[50],"Category":[{"fulltext":"Category:HF"}]}},
        "other":{"fulltext":"Other","fullurl":"https://www.sigidwiki.com/wiki/Other",
        "printouts":{"Frequencies":[1000000,30000000],"Mode":["USB"]}},
        "missing":{"fulltext":"Partial","fullurl":"https://www.sigidwiki.com/wiki/Partial","printouts":{}}
        }}}
        """#.utf8)
        let (entries, next) = try SignalCatalog.parse(fixture)
        let ft = entries.first { $0.name == "FT8" }!
        try check(next == 500 && entries.count == 3 && ft.categories == ["HF"], "pagination or missing fields")
        try check(ft.matches("14.074 MHz") && ft.matches("7074 kHz"), "frequency units")
        let other = entries.first { $0.name == "Other" }!
        try check(other.rank(at: 14074000, mode: "USB", width: nil, period: nil, spacing: nil).0 == 0,
                  "broad range plus receiver mode cannot identify a signal")
        let rank = entries.map { $0.rank(at: 14074000, mode: "USB", width: 49, period: 15, spacing: nil).0 }
        try check(rank[entries.firstIndex(where: { $0.name == "FT8" })!] == rank.max() && rank.min() == 0,
                  "specific schedule must outrank overlapping ranges and incomplete records")
        let previous = SignalCatalog(updated: Date(), signals: [ft])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(previous).write(to: directory.appendingPathComponent("catalog.json"))
        do {
            let truncated = Data(String(decoding: fixture, as: UTF8.self)
                .replacingOccurrences(of: #""query-continue-offset":500,"#, with: "").utf8)
            _ = try await SignalLibrary(folder: directory, fetch: { _, _ in truncated }).update()
            throw Failure.invalid("accepted truncated catalog")
        } catch SignalLibraryError.invalid {}
        try check(await library.load()?.signals.first?.name == "FT8", "lost offline library")
        let analyzer = SignalAnalyzer(rate: 2_048_000, targetOffset: -128000, span: 200...3400)!
        // Interleaved unsigned I/Q. The two tones alternate above a USB dial
        // that lies below the hardware center. Non-aligned chunks exercise buffering.
        func tone(_ bin: Int) -> [UInt8] {
            var bytes = [UInt8]()
            for i in 0..<262144 {
                let phase = 2 * Double.pi * Double(i) * Double(bin - 16384) / 262144
                bytes.append(UInt8(127.5 + 80 * cos(phase)))
                bytes.append(UInt8(127.5 + 80 * sin(phase)))
            }
            return bytes
        }
        let a = tone(128), b = tone(150)
        let quiet = [UInt8](repeating: 128, count: a.count)
        let dc = SignalAnalyzer(rate: 2_048_000, targetOffset: 0, span: -12500...12500)!
        dc.consume(quiet)
        try check(dc.result.width == nil && dc.result.peakOffset == nil, "DC bias mistaken for a carrier")
        analyzer.consume(quiet)
        try check(analyzer.result.width == nil, "silence classified as a signal")
        for _ in 0..<3 {
            for _ in 0..<3 {
                analyzer.consume(Array(a.prefix(1026)))
                analyzer.consume(Array(a.dropFirst(1026)))
                analyzer.consume(b)
            }
            for _ in 0..<4 { analyzer.consume(quiet) }
        }
        let m = analyzer.result
        try check(abs((m.peakOffset ?? 0) - 1171.875) < 8, "wrong USB peak")
        try check(abs((m.toneSpacing ?? 0) - 171.875) < 8, "tone shift")
        try check((175...215).contains(m.width ?? 0), "occupied bandwidth \(String(describing: m.width))")
        try check(abs((m.period ?? 0) - 1.28) < 0.01 && abs((m.burst ?? 0) - 0.768) < 0.01, "timing")
        try check(m.waterfallAges == m.rows.indices.map { Double($0) / 7.8125 }, "wrong saved FFT row ages")
        analyzer.consume(a, gap: true)
        try check(analyzer.result.period == nil, "gap must reset period")
        try check(analyzer.result.waterfallAges == nil, "gap must discard unverified row ages")
        let center = SignalAnalyzer(rate: 2_048_000, targetOffset: -128_137, span: -12500...12500)!
        let near = tone(0)
        let neighbor = tone(1024)
        let pair = zip(near, neighbor).map { UInt8((Int($0) + 2 * Int($1)) / 3) }
        for _ in 0..<5 { center.consume(pair) }
        let focused = center.result
        try check(abs((focused.centerOffset ?? 0) - 137) < 16 && (focused.width ?? 1e6) < 200,
                  "a stronger neighbor captured the center or occupied width")
        try check((focused.lowEdge ?? 200) < 137 && (focused.highEdge ?? 0) > 137, "RF edges")
        try check(abs((focused.peakOffset ?? 0) - 137) < 16, "peak must stay inside the detected signal")
        let clipped = SignalAnalyzer(rate: 2_048_000, targetOffset: -128000, span: -12500...12500)!
        clipped.consume(tone(1600))
        try check(clipped.result.clipped && clipped.result.centerOffset == nil && clipped.result.width == nil, "clipped carrier")
        try check(ft.rank(at: 0, mode: "", width: 50, period: nil, spacing: nil, audioOnly: true).0 == 0,
                  "audio width treated as RF")
        try check(ft.rank(at: 0, mode: "", width: nil, period: 15, spacing: nil, audioOnly: true).0 == 20,
                  "audio timing evidence missing")
        try check(ft.rank(at: 14074000, mode: "USB", width: 50, period: 15, spacing: nil).0 == 100,
                  "evidence score exceeds 100")
        let teletype = SignalReference(name: "Radio Teletype (RTTY)", source: ft.source, details: "",
            frequencies: [7040000], widths: [170], modes: ["USB"], modulations: [], categories: ["HF"],
            location: "", acf: "", picture: nil, audio: nil)
        try check(teletype.rank(at: 0, mode: "", width: nil, period: nil, spacing: 171.875, audioOnly: true).0 == 20,
                  "two-tone audio alone should give weak evidence")
        try check(teletype.rank(at: 7040000, mode: "USB", width: nil, period: nil, spacing: 171.875, audioOnly: true).0 == 88,
                  "known frequency, mode and spacing")
        print("Signal ID catalog, matching, offline recovery, I/Q width, offset, tone spacing, burst, period and gap checks passed")
        if CommandLine.arguments.contains("--live-wiki") {
            let fresh = try await library.update()
            try check(fresh.unknownCount >= 350 && Set(fresh.signals.map(\.id)).count == fresh.signals.count,
                      "missing or duplicated unidentified pages")
            guard let signal = fresh.signals.first(where: { $0.name == "FT8" }),
                  let image = signal.picture, let audio = signal.audio else { throw Failure.invalid("missing FT8") }
            for name in [image, audio] {
                let file = try await library.media(name)
                let cached = try await SignalLibrary(folder: directory).media(name)
                try check(file == cached && FileManager.default.fileExists(atPath: file.path), "uncached sample")
                try check(await library.inventory([name]).files[name] == file, "offline cache lookup")
            }
            print("Imported \(fresh.signals.count) records including \(fresh.unknownCount) unidentified and verified FT8 sample and waterfall")
            if CommandLine.arguments.contains("--check-sizes") {
                let plan = try await library.plan(fresh.mediaNames) { count in
                    if count.isMultiple(of: 350) {
                        FileHandle.standardError.write(Data("Checked \(count) files\n".utf8))
                    }
                }
                print("New files \(plan.files.count), bytes \(plan.bytes), cached \(plan.current), unavailable \(plan.unavailable.count)")
                print("Sample unavailable names", plan.unavailable.prefix(5))
                try check(plan.files.count + plan.current + plan.unavailable.count == fresh.mediaNames.count,
                          "incomplete media inventory")
                try check(plan.files.count > fresh.mediaNames.count * 9 / 10, "unexpected missing media")
                let samples = Set(fresh.signals.filter(\.unidentified).flatMap { [$0.picture, $0.audio].compactMap { $0 } })
                guard let recording = plan.files.first(where: { samples.contains($0.name) && $0.name.hasSuffix(".mp3") && $0.bytes < 500_000 }),
                      let waterfall = plan.files.first(where: { samples.contains($0.name) && $0.name.hasSuffix(".png") && $0.bytes < 500_000 })
                else { throw Failure.invalid("no unidentified examples available") }
                try await library.transfer([recording, waterfall]) { _ in }
                let cached = await library.inventory(samples)
                try check(cached.files[recording.name] != nil && cached.files[waterfall.name] != nil, "UNID audio or image missing")
                print("Verified unidentified sample and image through bulk transfer")
            }
        }
    }
}
