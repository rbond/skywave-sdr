import AppKit
import MapKit
import SwiftUI
@testable import SkywaveSDR

@_cdecl("aprs_symbol_check_main") func aprsSymbolCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        do {
            try APRSSymbolCheck.run()
            return 0
        } catch {
            print("FAIL \(error)")
            return 1
        }
    }
}

private enum APRSSymbolCheck {
    @MainActor static func run() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            checks += 1
            precondition(value(), message)
        }
        for table in APRSSymbol.Table.allCases {
            let symbols = APRSSymbol.symbols(in: table)
            check(symbols.count == 94 && Set(symbols.map(\.rawValue)).count == 94, "Every printable APRS symbol slot is available once")
            check(symbols.first?.character == "!" && symbols.last?.character == "~", "Full ASCII symbol range is browsable")
            for symbol in symbols {
                check(symbol.table == table && symbol.overlay == nil, "Plain tables do not invent overlays")
                check((0..<16).contains(symbol.spriteColumn) && (0..<6).contains(symbol.spriteRow), "Symbol addresses stay inside the original sheet")
            }
        }
        check(APRSSymbolCatalog.names.count == 159, "The bundled description index is present")
        check(APRSSymbol(rawValue: "/>")?.name == "Car", "Primary car description loads from the index")
        check(APRSSymbol(rawValue: "/_")?.name == "Weather station", "Weather symbol is available independently of cached weather")
        check(APRSSymbol(rawValue: "\\#")?.name == "Digipeater, green star", "Alternate symbols use the alternate index")
        check(APRSSymbol(rawValue: "/\"")?.name == "Reserved / unassigned", "Reserved slots never gain fabricated descriptions")
        for overlay in "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ" {
            let symbol = APRSSymbol(rawValue: String(overlay) + "&")!
            check(symbol.table == .alternate && symbol.baseCode == "\\&" && symbol.overlay == String(overlay), "Overlays select the alternate base while preserving the transmitted character")
        }
        for invalid in ["", "/", "/>>", "a>", "é>", "/>é", "/\n", "\u{0}>", "/ ", "!>"] {
            check(APRSSymbol(rawValue: invalid) == nil, "Malformed or noncanonical symbol \(invalid.debugDescription) has no invented glyph")
        }
        check(APRSSymbolCatalog.credits.contains("Licensing: Unknown") && APRSSymbolCatalog.credits.contains("CC BY-SA 4.0"),
              "Original mixed artwork status and description-data licence are preserved offline")
        for name in ["APRSSymbolPrimary", "APRSSymbolAlternate", "APRSSymbolOverlays"] {
            let image = NSImage(named: name)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            check(image?.width == 1024 && image?.height == 384, "\(name) contains the complete original 16×6 64px sprite")
        }

        func render<V: View>(_ view: V, scheme: ColorScheme = .light) throws -> Data {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
            renderer.scale = 2
            guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) else {
                preconditionFailure("Native SwiftUI symbol rendering failed")
            }
            return png
        }
        let codes = ["/>", "/_", "/#", "\\&", "R&", "I&", "1&"]
        let glyphs = try codes.map { try render(APRSStationMapIcon(symbol: $0, isSelected: false).padding(8)) }
        func pixels(_ png: Data) -> Data {
            let image = NSBitmapImageRep(data: png)!.cgImage!
            let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            context.clear(rect); context.draw(image, in: rect)
            return Data(bytes: context.data!, count: image.width * image.height * 4)
        }
        func samePixels(_ lhs: Data, _ rhs: Data) -> Bool {
            let left = pixels(lhs), right = pixels(rhs)
            // Core Graphics' colour conversion can round a few channels by one
            // byte between otherwise identical renders. Geometry must match.
            return left.count == right.count && zip(left, right).allSatisfy { abs(Int($0) - Int($1)) <= 1 }
        }
        check(Set(glyphs.map(pixels)).count == glyphs.count, "Car, weather, digipeater, gateway and overlay images render distinctly from the bundled artwork")
        let missing = try render(APRSStationMapIcon(symbol: nil, isWeather: false, isSelected: false).padding(8))
        let misleadingWeather = try render(APRSStationMapIcon(symbol: nil, isWeather: true, isSelected: false).padding(8))
        let malformed = try render(APRSStationMapIcon(symbol: "invalid", isWeather: true, isSelected: false).padding(8))
        try missing.write(to: URL(fileURLWithPath: ".build/aprs-symbol-check/fallback-none.png"))
        try misleadingWeather.write(to: URL(fileURLWithPath: ".build/aprs-symbol-check/fallback-weather.png"))
        try malformed.write(to: URL(fileURLWithPath: ".build/aprs-symbol-check/fallback-invalid.png"))
        check(samePixels(missing, misleadingWeather) && samePixels(missing, malformed), "Unknown/legacy symbols never infer a weather glyph from a newer weather packet")
        check(!glyphs.map(pixels).contains(pixels(missing)), "Known symbols do not silently render as the missing-asset fallback")
        let output = URL(fileURLWithPath: ".build/aprs-symbol-check")
        for scheme in [ColorScheme.light, .dark] {
            let page = VStack(alignment: .leading, spacing: 16) {
                ForEach(APRSSymbol.Table.allCases) { table in
                    Text(table.label).font(.headline)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(64)), count: 8), spacing: 8) {
                        ForEach(APRSSymbol.symbols(in: table)) { symbol in
                            VStack(spacing: 4) {
                                APRSStationMapIcon(symbol: symbol.rawValue, isSelected: false)
                                Text(symbol.rawValue).font(.caption.monospaced())
                            }.frame(width: 64, height: 56)
                        }
                    }
                }
                HStack(spacing: 16) {
                    ForEach(["R&", "I&", "L&", "1#"], id: \.self) { value in
                        VStack {
                            APRSStationMapIcon(symbol: value, isSelected: true)
                            Text(value).font(.caption.monospaced())
                        }
                    }
                    APRSStationMapIcon(symbol: nil, isWeather: true, isSelected: false)
                }
            }
            .padding(20).background(scheme == .light ? Color.white : Color.black)
            try capture(page, name: scheme == .light ? "symbols-light" : "symbols-dark",
                        scheme: scheme, width: 608, height: 1740)
        }
        func capture<V: View>(_ view: V, name: String, scheme: ColorScheme, width: CGFloat, height: CGFloat) throws {
            let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme)
                .frame(width: width, height: height, alignment: .topLeading)
                .background(scheme == .light ? Color.white : Color.black))
            let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: height),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
            window.alphaValue = 0; window.orderFront(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            window.setContentSize(.init(width: width, height: height)); host.layoutSubtreeIfNeeded()
            check(host.bounds.width == width && host.bounds.height == height, "\(name) retains its intended viewport")
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = bitmap.representation(using: .png, properties: [:])!
            try png.write(to: output.appendingPathComponent(name + ".png"))
            check(png.count > 4_000, "\(name) contains native controls and symbol artwork")
            window.contentView = nil; window.close()
        }
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .light ? "light" : "dark"
            try capture(APRSSymbolControlsPreview(), name: "controls-320-" + suffix,
                        scheme: scheme, width: 320, height: 440)
            try capture(APRSSymbolControlsPreview().environment(\.dynamicTypeSize, .accessibility3),
                        name: "controls-320-accessibility-" + suffix, scheme: scheme, width: 320, height: 620)
            try capture(APRSSymbolReferenceView().environment(\.studioMapDetail, true),
                        name: "reference-studio-" + suffix, scheme: scheme,
                        width: scheme == .light ? 620 : 460, height: scheme == .light ? 760 : 520)
        }
        try capture(APRSSymbolReferenceView(), name: "reference-native", scheme: .light, width: 620, height: 760)
        print("PASS: \(checks) APRS symbol assertions: both complete tables, canonical codes, overlay glyphs, bundled names/notices, actual native images, and honest legacy fallback. Native iPhone interaction remains a device check.")
    }
}

private struct APRSSymbolControlsPreview: View {
    @State private var filter = APRSMapFilter()
    @State private var camera = MapCameraPosition.automatic
    @State private var selection: String? = "N0DEMO-9"
    @State private var navigation = APRSMapNavigation(followingID: "N0DEMO-9", trackedIDs: ["N0DEMO-9", "N0BIKE-7"])
    private let targets = [
        APRSMapTarget(id: "N0DEMO-9", position: .init(latitude: 39.75, longitude: -104.99)),
        APRSMapTarget(id: "N0BIKE-7", position: .init(latitude: 39.74, longitude: -104.97))
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            APRSMapFilterControls(filter: $filter)
            APRSMapNavigationControls(navigation: $navigation, camera: $camera, selection: $selection, targets: targets)
            HStack(spacing: 12) {
                APRSStationMapIcon(symbol: "/>", isSelected: true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("N0DEMO-9").font(.headline)
                    APRSMapSymbolSummary(symbol: "/>")
                    Text("Position input: APRS-IS").font(.caption)
                }
            }
            HStack(spacing: 16) {
                APRSStationMapIcon(symbol: "/_", isSelected: false)
                APRSStationMapIcon(symbol: "R&", isSelected: false)
                APRSStationMapIcon(symbol: "1#", isSelected: false)
                APRSStationMapIcon(symbol: nil, isWeather: true, isSelected: false)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
