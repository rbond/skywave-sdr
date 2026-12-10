import Combine
import CoreLocation
import Foundation

@MainActor
final class RemoteAPRSModel: ObservableObject {
    @Published private(set) var state: RemoteAPRSState?
    /// Read-marker identity only. This never selects a radio or authorizes commands.
    @Published private(set) var conversationScope: String?
    @Published private(set) var preview: RemoteBeaconPreview?
    @Published private(set) var busy = false
    @Published private(set) var messagePreview: RemoteRadtelMessagePreview?
    @Published private(set) var messageBusy = false
    @Published private(set) var messageResult: String?
    private var messageRequest: UUID?
    private var messageToken: UUID?
    @Published private(set) var result: String?
    @Published private(set) var serviceBusy = false
    @Published private(set) var serviceResult: String?
    private var serviceRequest: UUID?
    private var requestID: UUID?
    private var token: UUID?

    func setConversationScope(_ value: String?) {
        let bounded = value.flatMap { !$0.isEmpty && $0.utf8.count <= 1_024 ? $0 : nil }
        guard conversationScope != bounded else { return }
        clear()
        conversationScope = bounded
    }

    func accept(_ state: RemoteAPRSState) {
        if let previous = self.state, previous.origin != state.origin || previous.messageState?.context != state.messageState?.context {
            cancelReview()
        }
        if let preview, !state.connected || state.beaconBlocker != nil
            || (preview.packetConnection != nil && preview.packetConnection?.id != state.packetConnection?.id) {
            cancelReview()
            result = "The packet connection changed. Review a new beacon."
        }
        if self.state?.revision != state.revision || self.state?.origin != state.origin || self.state?.messageState?.context != state.messageState?.context { self.state = state }
    }
    func clear() {
        state = nil; cancelReview(); result = nil; messageResult = nil
        serviceRequest = nil; serviceBusy = false; serviceResult = nil
    }
    func beginService(_ id: UUID) {
        cancelReview(); serviceRequest = id; serviceBusy = true; serviceResult = nil
    }
    @discardableResult func acceptServiceResult(_ result: RemoteBeaconResult) -> Bool {
        guard serviceRequest == result.id else { return false }
        serviceRequest = nil; serviceBusy = false; serviceResult = result.message
        return true
    }
    func serviceTimedOut() {
        guard serviceBusy else { return }
        serviceBusy = false; serviceResult = "No service reply arrived. Check the current APRS status before trying again."
    }
    func begin(_ id: UUID) {
        cancelReview()
        requestID = id; token = nil; preview = nil; result = nil; busy = true
    }
    @discardableResult func accept(_ preview: RemoteBeaconPreview) -> Bool {
        guard requestID == preview.id, token == nil, preview.radtelContext == state?.radtel?.context else { return false }
        self.preview = preview; busy = false
        return true
    }
    func confirm() -> UUID? {
        guard let preview, preview.expiresAt > .now, !busy else { return nil }
        token = preview.token; self.preview = nil; busy = true
        return token
    }
    @discardableResult func accept(_ result: RemoteBeaconResult) -> Bool {
        guard requestID == result.id || token == result.id else { return false }
        self.result = result.message; requestID = nil; token = nil; preview = nil; busy = false
        return true
    }
    func timedOut() {
        guard busy else { return }
        result = token == nil ? "The preview did not arrive. Reconnect and review again."
            : "No transmission result arrived. Check the Mac before trying again; the beacon may have reached the TNC."
        busy = false; preview = nil // Preserve IDs so a late result can still resolve uncertainty.
    }
    func cancelReview() {
        requestID = nil; token = nil; preview = nil; busy = false
        messageRequest = nil; messageToken = nil; messagePreview = nil; messageBusy = false
    }
    func beginMessage(_ id: UUID) {
        cancelReview(); messageRequest = id; messageBusy = true; messageResult = nil
    }
    @discardableResult func acceptMessagePreview(_ preview: RemoteRadtelMessagePreview) -> Bool {
        guard preview.id == messageRequest, messageToken == nil, preview.context == state?.messageState?.context else { return false }
        messagePreview = preview; messageBusy = false; return true
    }
    func confirmMessage() -> UUID? {
        guard let preview = messagePreview, preview.context == state?.messageState?.context,
              preview.expiresAt > .now, !messageBusy else { return nil }
        messagePreview = nil; messageToken = preview.token; messageBusy = true; return preview.token
    }
    @discardableResult func acceptMessageResult(_ result: RemoteBeaconResult) -> Bool {
        guard result.id == messageRequest || result.id == messageToken else { return false }
        messageRequest = nil; messageToken = nil; messagePreview = nil; messageBusy = false; messageResult = result.message; return true
    }
    func messageTimedOut() {
        guard messageBusy else { return }
        messagePreview = nil; messageBusy = false
        messageResult = "No reply arrived. Check the Mac and message history before retrying; the message may already be queued."
    }
}

/// One foreground fix, requested only when the user taps Use iPhone GPS.
@MainActor
final class RemoteBeaconLocation: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    @Published private(set) var fix: CLLocation?
    @Published private(set) var status = ""
    @Published private(set) var locating = false
    private let manager = CLLocationManager()
    private var timeout: Task<Void, Never>?
    override init() {
        super.init(); manager.delegate = self; manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }
    func request() {
        fix = nil; locating = true; status = "Getting an iPhone location…"
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways: requestFix()
        default: fail("Location access is unavailable. Enter coordinates or allow location access in Settings.")
        }
    }
    private func requestFix() {
        manager.requestLocation()
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            self?.fail("No recent GPS fix arrived. Try outdoors or enter coordinates.")
        }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard locating else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: requestFix()
        case .denied, .restricted: fail("Location permission was declined. You can enter coordinates instead.")
        default: break
        }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard locating, let location = locations.last,
              location.horizontalAccuracy.isFinite, location.horizontalAccuracy >= 0, abs(location.timestamp.timeIntervalSinceNow) < 30,
              RemoteBeaconDraft.validPosition(location.coordinate.latitude, location.coordinate.longitude) else {
            fail("No recent location is available. Try again or enter coordinates."); return
        }
        timeout?.cancel(); timeout = nil; locating = false; fix = location
        status = "iPhone fix ±\(Int(location.horizontalAccuracy.rounded())) m · \(location.timestamp.formatted(date: .omitted, time: .standard))"
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if locating { fail(error.localizedDescription) }
    }
    func cancel() {
        timeout?.cancel(); timeout = nil; manager.stopUpdatingLocation()
        if locating { status = "iPhone location request cancelled." }
        locating = false
    }
    private func fail(_ message: String) { cancel(); status = message }
}
