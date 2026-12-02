import AppKit
import SwiftUI

@main @MainActor struct LiveActivityChecks {
    static func main() async throws {
        let publisherChecks = try await checkActivityPublisher()
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        let folder = URL(fileURLWithPath: ".build/live-activity-layout")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let session = UUID()
        let samples: [(String, UInt32, String, String, Bool)] = [
            ("RTL-SDR Blog V4", 94_900_000, "Broadcast FM", "Bob’s M1 Mac", false),
            ("SDRplay RSP2pro", 14_074_000, "Amateur USB", "Bob’s M2 Mac", false),
            ("Kenwood TH-D74", 144_390_000, "FM", "Bob’s M1 Mac", true),
            (String(repeating: "Long receiver name ", count: 20), 1_420_405_752, "Amateur USB", String(repeating: "Mac ", count: 40), false)
        ]
        for (i, item) in samples.enumerated() {
            let state = RadioActivityState(receiver: item.0, frequency: item.1, mode: item.2, mac: item.3, receiving: true, confirmedAt: Date().addingTimeInterval(-5))
            let encoded = try JSONEncoder().encode(state)
            precondition(encoded.count < 4_096)
            let decoded = try JSONDecoder().decode(RadioActivityState.self, from: encoded)
            precondition(decoded == state)
            precondition(state.compactFrequency.count <= 7)
            for width in [320.0, 430.0] {
                let view = RadioActivityCard(state: state, stale: item.4, sessionID: session)
                    .padding(16).frame(width: width, alignment: .leading)
                    .background(Color(red: 0.025, green: 0.06, blue: 0.09))
                    .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = renderer.nsImage!
                let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
                precondition(bitmap.pixelsHigh > 180 && bitmap.pixelsHigh < 500)
                try bitmap.representation(using: .png, properties: [:])!
                    .write(to: folder.appendingPathComponent("card-\(i)-\(Int(width)).png"))
            }
        }
        precondition(RadioActivityState(receiver: "", frequency: 94_900_000, mode: "", mac: "", receiving: true).compactFrequency == "94.9")
        precondition(RadioActivityState(receiver: "", frequency: 14_074_000, mode: "", mac: "", receiving: true).frequencyLabel == "14.074000 MHz")
        precondition(RadioActivityState(receiver: "", frequency: 1_420_405_752, mode: "", mac: "", receiving: true).compactFrequency == "1.42")
        let compactSamples: [UInt32] = [94_900_000, 144_390_000, 14_074_000, 999_999_000, 1_420_405_752]
        for frequency in compactSamples {
            let state = RadioActivityState(receiver: "", frequency: frequency, mode: "", mac: "", receiving: true)
            for width in [28.0, 52.33, 62.33] {
                let view = RadioActivityCompactFrequency(state: state, stale: false)
                    .frame(width: width, height: 36.67).background(.black)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 4
                let bitmap = NSBitmapImageRep(data: renderer.nsImage!.tiffRepresentation!)!
                try bitmap.representation(using: .png, properties: [:])!
                    .write(to: folder.appendingPathComponent("compact-\(frequency)-\(Int(width)).png"))
            }
        }
        let unicode = RadioActivityState(receiver: String(repeating: "📻", count: 500), frequency: UInt32.max,
            mode: String(repeating: "📻", count: 500), mac: String(repeating: "📻", count: 500), receiving: false)
        let unicodeData = try JSONEncoder().encode(unicode)
        precondition(unicodeData.count < 4_096)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let proof = RadioActivityState(receiver: "Test", frequency: 94_900_000, mode: "FM", mac: "Mac", receiving: true, confirmedAt: now)
        precondition(RadioActivityFreshness.recent(proof, at: now.addingTimeInterval(12)))
        precondition(!RadioActivityFreshness.recent(proof, at: now.addingTimeInterval(12.001)))
        precondition(!RadioActivityFreshness.recent(proof, at: now.addingTimeInterval(-3)))
        precondition(RadioActivityFreshness.staleDate(for: proof) == now.addingTimeInterval(120))
        let later = RadioActivityState(receiver: "Test", frequency: 94_900_000, mode: "FM", mac: "Mac", receiving: true, confirmedAt: now.addingTimeInterval(30))
        precondition(later != proof && later.sameDisplay(as: proof))
        precondition(RadioActivityFreshness.shouldPublish(later, after: proof, publishedAt: now, now: now.addingTimeInterval(30)))
        precondition(!RadioActivityFreshness.shouldPublish(proof, after: proof, publishedAt: now, now: now.addingTimeInterval(30), force: true))
        let buffering = RadioActivityState(receiver: "Test", frequency: 94_900_000, mode: "FM", mac: "Mac", receiving: false, confirmedAt: now.addingTimeInterval(1))
        precondition(RadioActivityFreshness.shouldPublish(buffering, after: proof, publishedAt: now, now: now.addingTimeInterval(1)))
        var bufferingDisplay = buffering; bufferingDisplay.confirmedAt = Date().addingTimeInterval(-5)
        let bufferingView = RadioActivityCard(state: bufferingDisplay, stale: false, sessionID: session)
            .padding(16).frame(width: 320).background(Color(red: 0.025, green: 0.06, blue: 0.09))
            .environment(\.colorScheme, .dark)
        let bufferingRenderer = ImageRenderer(content: bufferingView)
        bufferingRenderer.scale = 2
        let bufferingBitmap = NSBitmapImageRep(data: bufferingRenderer.nsImage!.tiffRepresentation!)!
        try bufferingBitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("card-buffering-320.png"))
        let legacyData = try JSONSerialization.data(withJSONObject: ["receiver": "Test", "frequency": 94900000, "mode": "FM", "mac": "Mac", "receiving": true])
        let legacyState = try JSONDecoder().decode(RadioActivityState.self, from: legacyData)
        precondition(legacyState.confirmedAt == nil)
        print("PASS: \(publisherChecks) production activity-owner checks plus freshness boundaries and legacy metadata")
        print("PASS: bounded/round-trip display data, exact frequency and compact labels; production Live Activity card renders normal/stale/long fields at 320/430 points (Mac host, not an iOS screenshot)")
    }
}
