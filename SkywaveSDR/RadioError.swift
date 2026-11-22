import Foundation

enum RadioError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

/// Numeric driver failures can be logged without exposing packet/audio contents or paths.
struct SDRplayFailure: LocalizedError, CustomNSError, Sendable {
    let code: Int32
    let message: String
    var errorDescription: String? { message }
    static var errorDomain: String { "com.skywave.sdr.sdrplay" }
    var errorCode: Int { Int(code) }
    var errorUserInfo: [String: Any] { [NSLocalizedDescriptionKey: message] }
    // Bridge timeout/removal/overrun/unavailable and SDK hardware/service/pending errors.
    // Missing SDK/driver, invalid settings and incompatible versions require user action.
    var canReconnect: Bool { [-4, -5, -6, -9, 7, 14, 15, 16].contains(code) }
}
