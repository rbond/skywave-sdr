import AppKit
import CoreGraphics
import SwiftUI
@testable import SkywaveSDR

private struct PreviousWaterfall: View {
    let rows: [[Float]]
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.035)))
            let rowHeight = size.height / 100
            for (y, bins) in rows.prefix(100).enumerated() where !bins.isEmpty {
                let columns = WaterfallColumns(binCount: bins.count, normalized: 0...1)
                let columnWidth = size.width / CGFloat(columns.count)
                for x in 0..<columns.count {
                    let db = bins[columns.bins(in: x)].max() ?? -120
                    let strength = Double(min(1, max(0, (db + 85) / 65)))
                    let rect = CGRect(x: CGFloat(x) * columnWidth, y: CGFloat(y) * rowHeight,
                                      width: columnWidth + 0.5, height: rowHeight + 0.5)
                    context.fill(Path(rect), with: .color(Color(hue: 0.68 - strength * 0.55, saturation: 0.9, brightness: 0.12 + strength * 0.88)))
                }
            }
        }.clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

@MainActor private final class Samples: ObservableObject { @Published var rows: [[Float]] = [] }
private struct Renderer: View {
    @ObservedObject var samples: Samples
    let previous: Bool
    var body: some View {
        Group {
            if previous { PreviousWaterfall(rows: samples.rows) }
            else { WaterfallView(rows: samples.rows) }
        }.frame(width: 900, height: 320)
    }
}

@MainActor private func bytes(_ image: CGImage) -> [UInt8] {
    let data = image.dataProvider!.data!
    return Array(UnsafeBufferPointer(start: CFDataGetBytePtr(data), count: CFDataGetLength(data)))
}

@MainActor private func checkPixels() {
    let cache = WaterfallImageCache()
    precondition(cache.image(rows: [], historyDepth: 100, horizontalRange: 0...1) == nil)
    let levels: [Float] = [-120, -85, -72, -50, -20, 0]
    let image = cache.image(rows: [levels, levels.reversed().map { $0 }], historyDepth: 4, horizontalRange: 0...1)!
    let raw = bytes(image)
    precondition(image.width == levels.count && image.height == 4)
    for (x, level) in levels.enumerated() {
        let strength = Double(min(1, max(0, (level + 85) / 65)))
        let color = NSColor(Color(hue: 0.68 - strength * 0.55, saturation: 0.9, brightness: 0.12 + strength * 0.88)).usingColorSpace(.sRGB)!
        let expected = [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
        for channel in 0..<3 { precondition(abs(Int(raw[x * 4 + channel]) - expected[channel]) <= 3, "RF palette changed") }
        precondition(raw[x * 4 + 3] == 255 && Array(raw[x * 4..<x * 4 + 4]) == Array(raw[(levels.count * 2 - x - 1) * 4..<(levels.count * 2 - x) * 4]), "Newest/older row order changed")
    }
    precondition(Array(raw[levels.count * 2 * 4..<levels.count * 2 * 4 + 4]) == [9, 9, 9, 255])
    let frozen = raw
    precondition(cache.image(rows: [levels, levels.reversed().map { $0 }], historyDepth: 4, horizontalRange: 0...1) === image)
    let converted = cache.convertedRows
    var rows: [[Float]] = (0..<80).map { row in (0..<8192).map { -100 + Float(($0 + row) % 83) } }
    _ = cache.image(rows: rows, historyDepth: 100, horizontalRange: 0...1)
    for step in 0..<12 {
        rows.insert((0..<8192).map { -110 + Float(($0 + step * 3) % 90) }, at: 0); rows.removeLast()
        let before = cache.convertedRows
        let incremental = cache.image(rows: rows, historyDepth: 100, horizontalRange: 0...1)!
        precondition(cache.convertedRows == before + 1, "A new frame rerasterized retained history")
        let reference = WaterfallImageCache().image(rows: rows, historyDepth: 100, horizontalRange: 0...1)!
        precondition(bytes(incremental) == bytes(reference), "Incremental history reused the wrong rows")
    }
    precondition(cache.convertedRows > converted && bytes(image) == frozen, "A retained image was mutated")
    let zoom = cache.image(rows: rows, historyDepth: 100, horizontalRange: 0.25...0.75)!
    let fresh = WaterfallImageCache().image(rows: rows, historyDepth: 100, horizontalRange: 0.25...0.75)!
    precondition(bytes(zoom) == bytes(fresh), "Zoom reused bins from another frequency range")
    let peak = WaterfallImageCache().image(rows: [[-120, -120, -20, -120]], historyDepth: 1, horizontalRange: 0.5...0.75)!
    precondition(peak.width == 1 && bytes(peak)[0] > 200, "Zoomed channel peak was lost")
    let mixed = cache.image(rows: [[], [.nan, .infinity, -.infinity], [-60, -30]], historyDepth: 4, horizontalRange: 0...1)!
    precondition(mixed.width == 3 && mixed.height == 4)
    precondition(cache.image(rows: [levels], historyDepth: 0, horizontalRange: 0...1) == nil)
    precondition(cache.image(rows: [levels], historyDepth: Int.max, horizontalRange: 0...1) == nil)
    print("PASS: RF palette, newest-first ordering, blank history, unchanged/frozen image reuse, incremental/full pixel equality, one-row update cost, zoom bins and malformed/empty inputs")
}

@MainActor private func benchmark(previous: Bool) async -> Double {
    let samples = Samples()
    samples.rows = (0..<80).map { row in (0..<8192).map { -100 + Float(($0 + row) % 83) } }
    let host = NSHostingView(rootView: Renderer(samples: samples, previous: previous))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = host
    try? await Task.sleep(for: .milliseconds(250)); host.layoutSubtreeIfNeeded()
    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let start = ProcessCPUSample.current(at: ProcessInfo.processInfo.systemUptime)!
    for frame in 0..<30 {
        samples.rows.insert((0..<8192).map { -110 + Float(($0 + frame * 3) % 90) }, at: 0); samples.rows.removeLast()
        try? await Task.sleep(for: .milliseconds(15))
        host.layoutSubtreeIfNeeded(); host.cacheDisplay(in: host.bounds, to: bitmap)
    }
    let end = ProcessCPUSample.current(at: ProcessInfo.processInfo.systemUptime)!
    let name = previous ? "waterfall-previous.png" : "waterfall-cached.png"
    try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/hf-aviation-sources/\(name)"))
    window.contentView = nil; window.close()
    return (end.cpuSeconds - start.cpuSeconds) / 30
}

@_cdecl("waterfall_image_check_main")
func waterfallImageCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var done = false
        Task { @MainActor in
            checkPixels()
            let before = await benchmark(previous: true), after = await benchmark(previous: false)
            print(String(format: "MEASURE: 30 forced native RF waterfall renders, 80 x 8192-bin history: previous %.2f ms CPU/frame, cached %.2f ms CPU/frame", before * 1000, after * 1000))
            done = true
        }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
