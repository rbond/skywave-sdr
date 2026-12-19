import SwiftUI
#if os(iOS)
import UIKit
#endif

struct SatellitePassAlertSettings: View {
    @ObservedObject var alerts: SatellitePassAlerts
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Saved-pass notifications", isOn: Binding(get: { alerts.enabled }, set: { value in Task { await alerts.setEnabled(value) } }))
                        .disabled(alerts.changing)
                    Toggle("Automatically remind for all saved passes", isOn: Binding(get: { alerts.allSavedPasses }, set: { value in Task { await alerts.setAllSavedPasses(value) } }))
                        .disabled(alerts.changing || !alerts.enabled)
                    Text("You can also turn reminders on or off in each saved pass. These choices apply only to this device, including passes downloaded from your Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("One hour before the saved pass begins") {
                    Text(alerts.status).font(.callout)
                    Text("The notification includes the satellite, saved observing site and start time in that site’s time zone. Saving a pass less than one hour before it begins cannot create a reminder in the past.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Refresh Reminders", systemImage: "arrow.clockwise") { alerts.refresh() }.disabled(alerts.changing)
                    Button("Send Test in 5 Seconds", systemImage: "bell.badge") { Task { await alerts.sendTest() } }.disabled(alerts.changing)
                    #if os(iOS)
                    Button("Open Notification Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    #endif
                }
                Section {
                    Text("Once scheduled, the system can show reminders while Skywave is closed and without internet or a Mac connection. Notifications follow your device’s notification, sound and Focus settings. A sleeping or powered-off device may not alert at the scheduled time.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Up to 60 of the nearest reminders are kept in the app’s notification queue, with room reserved for other alerts. Reopen Skywave to refresh coverage for later passes when saving large lists. Deleting a saved pass cancels its pending reminder on this device.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .studioDetailPage("Pass Notifications", symbol: "bell", subtitle: "Manage reminders for saved passes on this device.")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { alerts.refresh() }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 650)
        #endif
    }
}

struct SatellitePassReminderControl: View {
    let saved: SatelliteSavedPass
    @ObservedObject var alerts: SatellitePassAlerts
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle("Remind me 1 hour before", isOn: Binding(get: { alerts.reminderSelected(for: saved.id) }, set: { value in Task { await alerts.setPassEnabled(saved.id, value) } }))
                .disabled(alerts.changing || saved.pass.start.addingTimeInterval(-3600) <= Date())
            if saved.pass.start.addingTimeInterval(-3600) <= Date() {
                Text("The one-hour reminder time has already passed for this saved pass.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if alerts.scheduledIDs.contains(saved.id) {
                Label("One-hour reminder scheduled on this device", systemImage: "bell.badge")
                    .font(.caption).foregroundStyle(.secondary)
            } else if alerts.reminderSelected(for: saved.id) {
                Text(alerts.status).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
