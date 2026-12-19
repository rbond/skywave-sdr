import Combine
import CoreLocation
import CoreWLAN
import Foundation

enum WiFiBand: String, CaseIterable, Sendable, Identifiable {
    case two = "2.4 GHz", five = "5 GHz", six = "6 GHz", unknown = "Unknown"
    var id: Self { self }

    init(_ channel: CWChannel?) {
        switch channel?.channelBand {
        case .band2GHz: self = .two
        case .band5GHz: self = .five
        case .band6GHz: self = .six
        default: self = .unknown
        }
    }

    var chartRange: ClosedRange<Int> {
        switch self {
        case .two: 0...15
        case .five: 30...184
        case .six: 0...236
        case .unknown: 0...236
        }
    }
}

struct WiFiChannel: Equatable, Sendable {
    let band: WiFiBand
    let number: Int?
    let width: Int?

    init(band: WiFiBand, number: Int?, width: Int?) {
        self.band = band
        self.number = number
        self.width = width
    }

    init(_ channel: CWChannel?) {
        band = WiFiBand(channel)
        number = channel?.channelNumber
        switch channel?.channelWidth {
        case .width20MHz: width = 20
        case .width40MHz: width = 40
        case .width80MHz: width = 80
        case .width160MHz: width = 160
        default: width = nil
        }
    }

    var widthLabel: String { width.map { "\($0) MHz" } ?? "—" }
}

struct WiFiAccessPoint: Identifiable, Sendable {
    let id = UUID()
    let name: String?
    let bssid: String?
    let channel: WiFiChannel
    let signal: Int
    let noise: Int?

    var displayName: String { name ?? "Name unavailable" }
    var bandLabel: String { channel.band.rawValue }
    var channelNumber: Int { channel.number ?? 0 }
    var widthMHz: Int { channel.width ?? 0 }
}

struct WiFiLink: Sendable {
    let powerOn: Bool
    let channel: WiFiChannel
    let name: String?
    let bssid: String?
    let signal: Int?
    let noise: Int?
    let rate: Double?

    var connected: Bool { powerOn && channel.number != nil && signal != nil }
    var snr: Int? {
        guard let signal, let noise else { return nil }
        return signal - noise
    }
}

struct WiFiSample: Identifiable {
    let id = UUID()
    let time: Date
    let signal: Int
    let noise: Int?
}

private enum WiFiScanError: LocalizedError {
    case unavailable, off

    var errorDescription: String? {
        switch self {
        case .unavailable: "No Wi-Fi interface is available."
        case .off: "Wi-Fi is off. Turn it on in System Settings to scan."
        }
    }
}

// Core WLAN scans block. Run scans and link reads serially off the UI thread.
private actor WiFiReader {
    private let client = CWWiFiClient.shared()

    func link() -> WiFiLink? {
        guard let interface = client.interface() else { return nil }
        let channel = WiFiChannel(interface.wlanChannel())
        let signal = interface.rssiValue()
        let noise = interface.noiseMeasurement()
        let rate = interface.transmitRate()
        return WiFiLink(powerOn: interface.powerOn(), channel: channel, name: interface.ssid(),
                        bssid: interface.bssid(), signal: signal < 0 ? signal : nil,
                        noise: noise < 0 ? noise : nil, rate: rate > 0 ? rate : nil)
    }

    func scan() throws -> [WiFiAccessPoint] {
        guard let interface = client.interface() else { throw WiFiScanError.unavailable }
        guard interface.powerOn() else { throw WiFiScanError.off }
        return try interface.scanForNetworks(withSSID: nil, includeHidden: true)
            .filter { $0.rssiValue < 0 }
            .map {
                WiFiAccessPoint(name: $0.ssid, bssid: $0.bssid, channel: WiFiChannel($0.wlanChannel),
                                signal: $0.rssiValue, noise: $0.noiseMeasurement < 0 ? $0.noiseMeasurement : nil)
            }
            .sorted { $0.signal > $1.signal }
    }
}

@MainActor
final class WiFiMonitor: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    @Published private(set) var link: WiFiLink?
    @Published private(set) var history: [WiFiSample] = []
    @Published private(set) var networks: [WiFiAccessPoint] = []
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published private(set) var scanning = false
    @Published private(set) var scanError: String?
    @Published private(set) var scannedAt: Date?

    private let reader = WiFiReader()
    private let location = CLLocationManager()
    @Published private(set) var awaitingPermission = false
    private var scanTask: Task<Void, Never>?

    override init() {
        super.init()
        location.delegate = self
        authorization = location.authorizationStatus
    }

    var hasLocationAccess: Bool {
        authorization == .authorizedAlways
    }

    func scanNearby() {
        guard !scanning, !awaitingPermission else { return }
        if authorization == .notDetermined {
            awaitingPermission = true
            location.requestWhenInUseAuthorization()
        } else {
            startScan()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let hadAccess = hasLocationAccess
        authorization = manager.authorizationStatus
        if hadAccess && !hasLocationAccess {
            stopScan()
            networks = []
            scannedAt = nil
            link = nil
            history = []
        }
        if awaitingPermission && authorization != .notDetermined {
            awaitingPermission = false
            startScan()
        }
    }

    func stopScan() {
        awaitingPermission = false
        scanTask?.cancel()
    }

    private func startScan() {
        scanning = true
        scanError = nil
        scanTask = Task { [weak self, reader] in
            defer { self?.scanning = false; self?.scanTask = nil }
            do {
                let result = try await reader.scan()
                try Task.checkCancellation()
                self?.networks = result
                self?.scannedAt = Date()
            } catch is CancellationError {
                // The system scan can finish after the window closes.
            } catch {
                if !Task.isCancelled { self?.scanError = error.localizedDescription }
            }
        }
    }

    func sampleWhileVisible() async {
        while !Task.isCancelled {
            let next = await reader.link()
            guard !Task.isCancelled else { return }
            if next?.channel != link?.channel || next?.bssid != link?.bssid || next?.name != link?.name {
                history = []
            }
            link = next
            if let next, next.connected, let signal = next.signal {
                let now = Date()
                history.removeAll { now.timeIntervalSince($0.time) > 90 }
                history.append(WiFiSample(time: now, signal: signal, noise: next.noise))
            } else {
                history = []
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }
}
