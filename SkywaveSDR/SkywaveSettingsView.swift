import SwiftUI

@MainActor
struct SkywaveSettingsView: View {
    @ObservedObject private var store = SongIdentificationStore.shared
    @State private var keyDraft = ""
    @State private var feedback: String?
    @State private var feedbackIsError = false
    @State private var isTesting = false
    @State private var testTask: Task<Void, Never>?

    private var trimmedKey: String { keyDraft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Appearance", systemImage: "rectangle.3.group")
                        .font(.title2.weight(.medium))
                    ReceiverDeskLayoutPicker()
                        .pickerStyle(.segmented)
                    StudioAppearanceSettings()
                    Text("Applies to Receiver Desk, live aircraft, APRS and ship maps, Signal Discovery, Signal ID, scanning, spectrum tools, digital modes, weather, satellite tools and Diagnostics & Support on this Mac. Your connected radios keep running.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Divider()
                openAIHeading
                credentialForm
                Text("Used only when you choose About This Song. OpenAI receives the matched title and artist, and API usage applies. The key stays in this Mac’s Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
                recognitionSettings
            }
            .padding(28)
        }
        .frame(minWidth: 480, idealWidth: 590, minHeight: 450)
        .onAppear { store.refreshCredentials() }
        .onDisappear {
            testTask?.cancel()
            testTask = nil
            isTesting = false
            keyDraft = ""
        }
    }

    private var openAIHeading: some View {
        HStack(alignment: .top, spacing: 13) {
            Image(systemName: "sparkles")
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 42, height: 42)
                .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text("OpenAI").font(.title2.weight(.medium))
                Text("Optional details for the songs you discover.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Text("Optional")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.quaternary, in: Capsule())
        }
    }

    private var credentialForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("API key").font(.callout.weight(.medium))
                SecureField(store.hasOpenAIKey ? "Enter a replacement key" : "Paste your OpenAI API key", text: $keyDraft)
                    .textFieldStyle(.roundedBorder)
                    .privacySensitive()
                    .disabled(isTesting)
                    .onSubmit(saveKey)
                    .onChange(of: keyDraft) { _, value in
                        if !value.isEmpty { feedback = nil }
                    }
            }
            HStack(spacing: 8) {
                Label(store.hasOpenAIKey ? "Saved in this Mac’s Keychain" : "No key saved", systemImage: store.hasOpenAIKey ? "lock.fill" : "key")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(store.hasOpenAIKey ? "Replace Key" : "Save Key", action: saveKey)
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmedKey.isEmpty || isTesting)
            }
            HStack(spacing: 14) {
                Button("Test Connection", action: testConnection)
                    .disabled(isTesting || (trimmedKey.isEmpty && !store.hasOpenAIKey))
                if isTesting { ProgressView().controlSize(.small) }
                if store.hasOpenAIKey {
                    Button("Remove Key", role: .destructive, action: removeKey)
                        .disabled(isTesting)
                }
                Spacer()
                Link("Create an API Key", destination: URL(string: "https://platform.openai.com/api-keys")!)
                    .font(.caption)
            }
            Text("Test Connection sends a small billable API request.")
                .font(.caption).foregroundStyle(.secondary)
            if let feedback {
                Label(feedback, systemImage: feedbackIsError ? "exclamationmark.triangle" : "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(feedbackIsError ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = store.credentialError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(18)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
    }

    private var recognitionSettings: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Song Identification").font(.headline)
            LabeledContent("Recognition", value: "ShazamKit")
            LabeledContent("Starts", value: "When you click Identify Song")
            Label {
                Text("Song identification works without an OpenAI key. Your music keeps playing while Skywave identifies the live receiver audio.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "shield.lefthalf.filled")
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.top, 5)
        }
        .font(.callout)
    }

    private func saveKey() {
        guard !trimmedKey.isEmpty, !isTesting else { return }
        do {
            try SongCredentialStore.save(trimmedKey)
            keyDraft = ""
            store.refreshCredentials()
            setFeedback("API key saved.")
        } catch {
            setFeedback(error.localizedDescription, isError: true)
        }
    }

    private func removeKey() {
        do {
            try SongCredentialStore.remove()
            keyDraft = ""
            store.refreshCredentials()
            setFeedback("API key removed. Song identification is still available.")
        } catch {
            setFeedback(error.localizedDescription, isError: true)
        }
    }

    private func testConnection() {
        guard !isTesting else { return }
        let key: String
        do {
            guard let savedKey = trimmedKey.isEmpty ? try SongCredentialStore.load() : trimmedKey,
                  !savedKey.isEmpty else { return }
            key = savedKey
        } catch {
            setFeedback(error.localizedDescription, isError: true)
            return
        }
        feedback = nil
        isTesting = true
        testTask = Task {
            do {
                try await OpenAISongDetailsClient().testConnection(key: key)
                try Task.checkCancellation()
                setFeedback(trimmedKey.isEmpty ? "Connection successful." : "Connection successful. Save this key to use it.")
            } catch is CancellationError {
                // Closing Settings cancels the explicit connection check.
            } catch {
                if !Task.isCancelled { setFeedback(error.localizedDescription, isError: true) }
            }
            isTesting = false
            testTask = nil
        }
    }

    private func setFeedback(_ message: String, isError: Bool = false) {
        feedback = message
        feedbackIsError = isError
    }
}
