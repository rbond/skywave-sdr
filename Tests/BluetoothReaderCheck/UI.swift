import AppKit
import SwiftUI
@testable import SkywaveSDR

@MainActor private final class Watch: BluetoothGATTLink {
    let heart = BluetoothCharacteristic(id: UUID(), uuid: "2A37", readable: false, subscribable: true)
    let battery = BluetoothCharacteristic(id: UUID(), uuid: "2A19", readable: true, subscribable: true)
    var onEvent: ((BluetoothGATTEvent) -> Void)?
    func connect(_ id: UUID) {
        onEvent?(.connected)
        onEvent?(.services([
            BluetoothService(id: UUID(), uuid: "180F", characteristics: [battery]),
            BluetoothService(id: UUID(), uuid: "180D", characteristics: [heart]),
            BluetoothService(id: UUID(), uuid: "180A", characteristics: [
                .init(id: UUID(), uuid: "2A24", readable: true, subscribable: false)
            ])
        ], warning: nil))
    }
    func read(_ id: UUID) { onEvent?(.value(id, Data([77]), error: nil)) }
    func subscribe(_ enabled: Bool, to id: UUID) { onEvent?(.subscription(id, active: enabled, error: nil)) }
    func disconnect() {}
}

@MainActor private func render<V: View>(_ view: V, name: String, width: CGFloat = 940, height: CGFloat = 640) async {
    let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.alphaValue = 0
    window.orderFront(nil)
    try? await Task.sleep(for: .milliseconds(350))
    host.layoutSubtreeIfNeeded()
    precondition(host.bounds.size == CGSize(width: width, height: height), "Clipped \(name) · \(host.bounds.size)")
    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let url = URL(fileURLWithPath: ".build/BluetoothReaderCheck/\(name).png")
    try! bitmap.representation(using: .png, properties: [:])!.write(to: url)
    window.contentView = nil
    window.close()
}

@_cdecl("bluetooth_reader_ui") func mainUI() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            await render(BluetoothView(), name: "idle")
            let device = NearbyBluetoothDevice(id: UUID(), name: "fēnix 7X · Test watch", connectable: true,
                services: ["180D", "180F"], manufacturerData: Data([0x87, 0x00, 0xAB, 0x7F]), lastSeen: .now)
            let link = Watch()
            let end = Date()
            var now = end
            let reader = BluetoothReader(clock: { now }, makeLink: { link })
            reader.connect(device)
            for index in 0...119 {
                now = end.addingTimeInterval(Double(index - 119))
                let bpm = UInt8(72 + Int(5 * sin(Double(index) * 0.12)))
                link.onEvent?(.value(link.heart.id, Data([0x16, bpm, 0x4C, 0x03]), error: nil))
            }
            reader.read(link.battery.id)
            await render(ScrollView { BluetoothReaderPanel(reader: reader, device: device).padding(22) }, name: "watch")
            reader.disconnect()
            await render(ScrollView { BluetoothDevicePreview(device: device, canConnect: true, connect: {}).padding(22) },
                         name: "advertisement", height: 200)
            finished = true
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        print("Mac Bluetooth window, watch and advertisement renders passed with simulated readings.")
        return 0
    }
}
