import SwiftUI

// Share only the display choice with WidgetKit using the existing app group.
// Changing it must never end or restart a Live Activity.
enum PhoneGlanceStyle {
    private static let key = "remoteStudioEnabled"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: SatelliteWidgetFile.group) }
    static var studio: Bool { defaults?.bool(forKey: key) == true }

    static func publish(_ enabled: Bool) -> Bool {
        guard let defaults, defaults.bool(forKey: key) != enabled else { return false }
        defaults.set(enabled, forKey: key)
        return true
    }

    // System activity views use a dark canvas even when the app is light.
    static let canvas = Color(red: 0.08, green: 0.10, blue: 0.14)
    static let accent = Color(red: 0.51, green: 0.80, blue: 1)
}
