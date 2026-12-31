import Combine
import Foundation
import Network

@MainActor enum LifecycleEndpoint {
    static var port: NWEndpoint.Port?
    static var name = ""
    static func resolve(_ endpoint: NWEndpoint) -> NWEndpoint {
        // Bonjour discovery is real; use loopback for the data connection so
        // host firewall/mDNS resolution cannot route the check to the LAN.
        guard case .service(let service, _, _, _) = endpoint, service == name, let port else {
            preconditionFailure("Unexpected test endpoint")
        }
        return .hostPort(host: .ipv4(.loopback), port: port)
    }
}

// Only iOS platform/audio output is replaced. The production client, Bonjour,
// TLS transport, protocol and display models run unchanged on this Mac host.
struct UIDevice {
    static let current = UIDevice()
    let name = "Lifecycle check"
}
final class AVAudioSession: @unchecked Sendable {
    static let interruptionNotification = Notification.Name("LifecycleInterruption")
    static let routeChangeNotification = Notification.Name("LifecycleRouteChange")
    enum Category { case playback }
    enum Mode { case `default` }
    enum RouteChangeReason: UInt { case oldDeviceUnavailable = 2 }
    struct SetActiveOptions: OptionSet {
        let rawValue: Int
        static let notifyOthersOnDeactivation = Self(rawValue: 1)
    }
    static let session = AVAudioSession()
    static func sharedInstance() -> AVAudioSession { session }
    func setCategory(_ category: Category, mode: Mode) throws {}
    func setActive(_ active: Bool, options: SetActiveOptions = []) throws {}
}
let AVAudioSessionRouteChangeReasonKey = "routeReason"

final class RemoteAudioPlayback: @unchecked Sendable {
    private let lock = NSLock()
    private var active = false
    private static let counterLock = NSLock()
    nonisolated(unsafe) private static var count = 0
    static var received: Int { counterLock.withLock { count } }
    @MainActor private(set) static var activeEqualizer: PlaybackEqualizerControls?
    var onFailure: (@Sendable (String) -> Void)?
    @MainActor func setActive(_ value: Bool, equalizer: PlaybackEqualizerControls? = nil) {
        Self.activeEqualizer = value ? equalizer : nil
        lock.withLock { active = value }
    }
    func reset() {}
    func diagnostics() -> String { "Test audio sink" }
    func receive(_ chunk: RemoteAudioChunk) {
        guard lock.withLock({ active }) else { return }
        precondition((try? chunk.stereoSamples()) != nil)
        Self.counterLock.withLock { Self.count += 1 }
    }
}

/// ActivityKit itself requires an iPhone. Record the production client's
/// desired presentation and session identity on this host.
@MainActor final class RemoteLiveActivity {
    private(set) var state: RadioActivityState?
    private(set) var sessionID: UUID?
    func refresh(_ state: RadioActivityState?, canStart: Bool, enabled: Bool) {
        self.state = enabled ? state : nil
        if self.state == nil { sessionID = nil }
        else if sessionID == nil && canStart { sessionID = UUID() }
    }
}
