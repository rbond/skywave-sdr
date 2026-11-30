import AppKit
import SwiftUI

@main @MainActor struct APRSActivityChecks {
    static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        let folder = URL(fileURLWithPath: ".build/aprs-background/renders")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = Date()
        var samples: [(String, APRSActivityState, Bool)] = [
            ("monitoring", .init(adapter: "B.B. Link", packets: 138, stations: 24, lastSource: "WH6AZ-7", lastPacketAt: now.addingTimeInterval(-30), startedAt: now.addingTimeInterval(-600), radioCheckedAt: now, phase: .monitoring, background: false), false),
            ("background", .init(adapter: "B.B. Link", packets: 243, stations: 37, lastSource: "N0CALL-15", lastPacketAt: now.addingTimeInterval(-95), startedAt: now.addingTimeInterval(-1800), radioCheckedAt: now.addingTimeInterval(-120), phase: .monitoring, background: true), false),
            ("checking", .init(adapter: "B.B. Link", packets: 0, stations: 0, lastSource: nil, lastPacketAt: nil, startedAt: now, radioCheckedAt: nil, phase: .checking, background: false), false),
            ("stale", .init(adapter: "B.B. Link", packets: 999_999_999, stations: 500, lastSource: "ABCDEF-15", lastPacketAt: now.addingTimeInterval(-3600), startedAt: now.addingTimeInterval(-7200), radioCheckedAt: now.addingTimeInterval(-3600), phase: .monitoring, background: true), true)
        ]
        samples.append(("verified", .init(adapter: "B.B. Link", packets: 243, stations: 37, lastSource: "N0CALL-15", lastPacketAt: now.addingTimeInterval(-95), startedAt: now.addingTimeInterval(-1800), radioCheckedAt: now, phase: .monitoring, background: true, tuning: .init(band: 1, frequency: 144_390_000, bitsPerSecond: 1200, verifiedAt: now.addingTimeInterval(-130))), false))
        samples.append(("verified-precise", .init(adapter: "B.B. Link", packets: 999_999_999, stations: 500, lastSource: "N0CALL-15", lastPacketAt: now.addingTimeInterval(-95), startedAt: now.addingTimeInterval(-1800), radioCheckedAt: now, phase: .monitoring, background: false, tuning: .init(band: 0, frequency: 145_825_125, bitsPerSecond: 9600, verifiedAt: now.addingTimeInterval(-130))), false))
        samples.append(("setup", .init(adapter: "B.B. Link", packets: 243, stations: 37, lastSource: "N0CALL-15", lastPacketAt: now.addingTimeInterval(-95), startedAt: now, radioCheckedAt: now, phase: .configuring, background: false), false))
        for (name, state, stale) in samples {
            for width in [320.0, 430.0] {
                let view = APRSActivityCard(state: state, stale: stale).frame(width: width)
                    .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: view); renderer.scale = 2
                guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                      let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) else {
                    fatalError("Could not render APRS card")
                }
                precondition(bitmap.pixelsHigh <= 360 && bitmap.pixelsHigh >= 200, "APRS card exceeds Lock Screen height budget")
                try png.write(to: folder.appendingPathComponent("\(name)-\(Int(width)).png"))
            }
            for width in [28.0, 52.0, 62.0] {
                let compact = APRSActivityCompact(state: state, stale: stale).frame(width: width, height: 36)
                    .background(.black).environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: compact); renderer.scale = 3
                let bitmap = NSBitmapImageRep(data: renderer.nsImage!.tiffRepresentation!)!
                try bitmap.representation(using: .png, properties: [:])!
                    .write(to: folder.appendingPathComponent("compact-\(name)-\(Int(width)).png"))
            }
        }
        print("PASS: APRS production cards and compact regions rendered at 320/430 and 28/52/62 points; monitoring, background, checking, stale and large counters. Mac host render, not a system iPhone screenshot.")
    }
}
