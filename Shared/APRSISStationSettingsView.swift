import SwiftUI

/// The shared station/login editor. Feed-area edits remain separate from the
/// station identity and never silently become a transmitted position.
struct APRSISStationSettingsView: View {
    @Binding var settings: APRSISSettings
    @ObservedObject var credentials: APRSISCredentialStore
    let running: Bool
    @State private var passcodeEntry = ""
    @State private var entryProblem: String?

    var body: some View {
        Group {
            stationCallsignField
                .disabled(running)
            Text("Use your callsign with a different SSID for each app or radio. Numeric suffixes 1–15 offer the broadest radio compatibility; an Internet-only suffix may also contain letters.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("APRS-IS access", selection: $settings.accessMode) {
                ForEach(APRSISAccessMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu).disabled(running)
            if settings.accessMode == .transmit {
                securePasscodeField.disabled(running)
                #if os(iOS)
                VStack(alignment: .leading, spacing: 8) { saveButton; removeButton }
                    .fixedSize(horizontal: false, vertical: true)
                #else
                HStack(spacing: 12) { saveButton; removeButton }
                #endif
                Text(credentials.status).font(.caption).foregroundStyle(.secondary)
                if let problem = entryProblem ?? credentials.error {
                    Text(problem).font(.caption).foregroundStyle(.orange)
                }
                if credentials.state == .unavailable {
                    Button("Check Stored Passcode", systemImage: "arrow.clockwise") {
                        entryProblem = nil
                        credentials.refresh(callsign: settings.callsign)
                    }
                    .buttonStyle(.bordered).labelStyle(.titleAndIcon)
                    .disabled(running || (try? APRSISCredentialStore.baseCallsign(settings.callsign)) == nil)
                }
                Text("Enter your issued or existing APRS-IS passcode. Your aprs.fi password is different. The passcode is stored only in this device’s Keychain and applies to the base callsign, regardless of SSID.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("After a verified login, use Beacon Now or Messages. Each new beacon and message has its own review before sending via APRS-IS.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Receive Only connects without a transmit passcode. A stored passcode is retained for this station and is not used in this mode.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if running {
                Text("Disconnect APRS-IS to change the station, access mode or stored passcode.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { refreshCredentialMetadata() }
        .onChange(of: settings.callsign) { _, _ in
            passcodeEntry = ""; entryProblem = nil
            refreshCredentialMetadata()
        }
        .onChange(of: settings.accessMode) { _, _ in
            passcodeEntry = ""; entryProblem = nil
            refreshCredentialMetadata()
        }
        .onChange(of: running) { _, running in if running { passcodeEntry = ""; entryProblem = nil } }
        .onDisappear { passcodeEntry = "" }
    }

    private var stationCallsignField: some View {
        TextField("APRS-IS station callsign / SSID", text: $settings.callsign)
            #if os(iOS)
            .textInputAutocapitalization(.characters).autocorrectionDisabled()
            #endif
            .accessibilityLabel("APRS-IS station callsign and SSID")
    }

    private var securePasscodeField: some View {
        SecureField("APRS-IS passcode", text: $passcodeEntry)
            #if os(iOS)
            .keyboardType(.numberPad).textInputAutocapitalization(.never).autocorrectionDisabled()
            #endif
            .accessibilityLabel("APRS-IS transmit passcode")
    }

    private var saveButton: some View {
        Button("Save Passcode", systemImage: "key") {
            do {
                try credentials.save(passcodeEntry, callsign: settings.callsign)
                passcodeEntry = ""; entryProblem = nil
            } catch { entryProblem = error.localizedDescription }
        }
        .buttonStyle(.bordered).labelStyle(.titleAndIcon)
        .disabled(running || passcodeEntry.isEmpty)
    }

    private var removeButton: some View {
        Button("Remove Stored Passcode", systemImage: "trash", role: .destructive) {
            do {
                try credentials.remove(callsign: settings.callsign)
                passcodeEntry = ""; entryProblem = nil
            } catch { entryProblem = error.localizedDescription }
        }
        .buttonStyle(.bordered).labelStyle(.titleAndIcon)
        .disabled(running || credentials.checkedCallsign == nil || credentials.state == .missing)
    }

    private func refreshCredentialMetadata() {
        guard settings.accessMode == .transmit else { return }
        credentials.refresh(callsign: settings.callsign)
    }
}
