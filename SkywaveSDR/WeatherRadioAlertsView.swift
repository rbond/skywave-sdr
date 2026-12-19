import SwiftUI
import UserNotifications

struct WeatherRadioAlert: Identifiable, Codable {
    var id = UUID()
    let header: SAMEHeader
    let channelID: Int
    let receivedAt: Date

    var issuedAt: Date? { header.issued(near: receivedAt) }
    var expiresAt: Date? { issuedAt?.addingTimeInterval(Double(header.validityMinutes) * 60) }

    static func areaCodes(_ text: String) -> [String]? {
        let codes = text.split { $0.isWhitespace || $0 == "," }
        guard codes.allSatisfy({ $0.utf8.count == 6 && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        return codes.map(String.init)
    }
}

struct WeatherRadioAlertsView: View {
    @Environment(\.studioMapDetail) private var studio
    let alerts: [WeatherRadioAlert]
    let listening: Bool
    @Binding var areaFilter: String
    @Binding var notifications: Bool
    @Binding var alertSound: Bool
    @Binding var recordAlerts: Bool

    @State private var showTests = true
    @State private var notificationStatus: String?

    private var visibleAlerts: [WeatherRadioAlert] {
        let codes = WeatherRadioAlert.areaCodes(areaFilter) ?? []
        return alerts.filter { (showTests || !$0.header.isTest) && $0.header.matches(codes) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 7 : 10) {
            HStack {
                TextField("SAME area codes", text: $areaFilter, prompt: Text("All areas"))
                    .textFieldStyle(.roundedBorder)
                    .help("Enter six-digit SAME codes separated by commas or spaces. Leave blank for all areas.")
                Link("Look Up Codes", destination: URL(string: "https://www.weather.gov/nwr/counties")!)
            }
            HStack {
                Toggle("Show Tests", isOn: $showTests)
                Toggle("Record Alerts", isOn: $recordAlerts)
                    .help("Save audio from matching non-test alerts to Recordings.")
                Toggle("Mac Notifications", isOn: Binding(get: { notifications }, set: setNotifications))
            }
            HStack {
                Toggle("Alert Sound", isOn: $alertSound)
                    .help("Play a chime for matching non-test alerts, even when WX audio is muted.")
                Button("Test Sound") { WeatherRadioAlertSound.play() }
                Spacer()
            }
            Text("Alert sounds play even when WX audio is muted. Your Mac’s output volume still applies.")
                .font(.caption).foregroundStyle(.secondary)
            if WeatherRadioAlert.areaCodes(areaFilter) == nil {
                Text("Enter six digits for each SAME area code. Alert sounds, notifications and automatic recording wait for a valid filter.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let notificationStatus {
                Text(notificationStatus).font(.caption).foregroundStyle(.secondary)
            }
            List(visibleAlerts) { alert in
                alertRow(alert)
            }
            .studioDetailList(studio)
            .overlay {
                if visibleAlerts.isEmpty {
                    ContentUnavailableView("No Matching Alerts", systemImage: "bell",
                                           description: Text(listening ? "Waiting for a SAME alert or test on the tuned channel."
                                                                      : "Click Listen to start monitoring the selected channel."))
                }
            }
        }
        .studioToolPanel(studio, padding: 8)
        .task {
            if notifications, await UNUserNotificationCenter.current().notificationSettings().authorizationStatus != .authorized {
                notificationStatus = "Allow Skywave SDR notifications in System Settings."
            }
        }
    }

    private func alertRow(_ alert: WeatherRadioAlert) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if studio {
                    Label(alert.header.title, systemImage: alert.header.isTest ? "bell" : "bell.badge")
                        .font(.headline).foregroundStyle(StudioDeskColors.highlight)
                } else { Text(alert.header.title).font(.headline) }
                if alert.header.isTest {
                    Text("Test").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text("WX\(alert.channelID) · \(alert.receivedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("SAME areas  \(alert.header.areas.joined(separator: ", "))")
            if let issued = alert.issuedAt, let expires = alert.expiresAt {
                Text("Issued \(issued.formatted(date: .abbreviated, time: .shortened)) · Valid until \(expires.formatted(date: .abbreviated, time: .shortened))")
            }
            Text([alert.header.originator, alert.header.sender, alert.header.event].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        .font(.callout)
        .textSelection(.enabled)
        .padding(.vertical, 3)
    }

    private func setNotifications(_ enabled: Bool) {
        notifications = enabled
        notificationStatus = nil
        guard enabled else { return }
        Task {
            do {
                let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
                if notifications && !allowed { notificationStatus = "Allow Skywave SDR notifications in System Settings." }
            } catch {
                if notifications { notificationStatus = error.localizedDescription }
            }
        }
    }
}
