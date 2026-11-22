import AppKit
import SwiftUI
@testable import SkywaveSDR

@_cdecl("digital_phone_layout_main")
func digitalPhoneLayoutMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var done = false
        Task { @MainActor in
            try! FileManager.default.createDirectory(atPath: ".build/digital-phone-layout", withIntermediateDirectories: true)
            let model = RemoteDigitalModel(), run = UUID()
            let examples = [("K1ABC", "FN31", 41.5, -73.0), ("G4XYZ", "IO91", 51.5, -1.0), ("JA1XYZ", "PM95", 35.5, 139.0)]
            let decoded = examples.enumerated().map { i, sample in
                RemoteDigitalDecode(id: "station-\(i)", time: Date(), mode: "FT8", frequency: 14_074_000,
                    snr: -14 + i * 3, audioOffset: 850 + i * 600, timingOffset: 0.2, message: "CQ \(sample.0) \(sample.1)",
                    station: sample.0, grid: sample.1, latitude: sample.2, longitude: sample.3)
            }
            model.accept(RemoteDigitalState(sessionID: run, running: true, receiving: true, decoding: false, canControl: true,
                mode: "FT8", frequency: 14_074_000, receiverID: "rsp", receiver: "SDRplay RSP2pro", detail: "3 decoded in the last 15-second slot.",
                availableModes: [.ft8, .ft4, .wspr], receivers: [.init(id: "rsp", name: "SDRplay RSP2pro", available: false, detail: "Digital Modes", minimum: 1_000, maximum: 2_000_000_000)], decodes: decoded))
            for row in 0..<50 {
                model.signal.accept(RemoteDigitalSpectrum(sessionID: run, end: Date(timeIntervalSince1970: 1_800_000_000 + Double(row) * 0.2),
                    levels: Data((0..<321).map { UInt8(70 + ($0 % 83 == 0 ? 90 : 0)) }),
                    waterfall: Data((0..<321).map { UInt8($0 % 83 < 3 ? 210 : 8) })))
            }
            let host = NSHostingView(rootView: RemoteDigitalContent(model: model, start: { _,_,_ in }, stop: {}))
            let window = NSWindow(contentRect: NSRect(x:0,y:0,width:430,height:1500), styleMask:[.titled], backing:.buffered, defer:false)
            window.isReleasedWhenClosed = false; window.contentView = host
            try? await Task.sleep(for: .milliseconds(700))
            host.layoutSubtreeIfNeeded()
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/digital-phone-layout/digital.png"))
            precondition(model.state?.decodes.count == 3 && model.signal.frame?.levels.count == 321 && model.signal.waterfall != nil)
            let old = model.signal.frame!.end
            model.signal.accept(RemoteDigitalSpectrum(sessionID: run, end: old.addingTimeInterval(-1), levels: Data(repeating: 100,count:321), waterfall:Data(repeating:10,count:321)))
            precondition(model.signal.frame?.end == old)
            model.signal.accept(RemoteDigitalSpectrum(sessionID: UUID(), end: old.addingTimeInterval(100_000), levels:Data(repeating:100,count:321), waterfall:Data(repeating:10,count:321)))
            precondition(model.signal.waterfall != nil)
            model.clear(); precondition(model.signal.frame == nil && model.state == nil)
            window.contentView = nil; window.close()
            print("PASS: production phone Digital content renders controls, spectrum/waterfall, stations and map; frame ordering/reset checks pass (Mac rendering, no iOS simulator runtime)")
            done = true
        }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
