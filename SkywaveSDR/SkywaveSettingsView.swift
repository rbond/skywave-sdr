import SwiftUI

@MainActor
struct SkywaveSettingsView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    @ObservedObject private var store: SongIdentificationStore
    private var studio: Bool { layout == .studio }
    @State private var keyDraft = ""
    @State private var feedback: String?
    @State private var feedbackIsError = false
    @State private var isTesting = false
    @State private var testTask: Task<Void, Never>?

    private var trimmedKey: String { keyDraft.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(store: SongIdentificationStore? = nil) { self.store = store ?? .shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: studio ? 14 : 24) {
                VStack(alignment: .leading, spacing: 12) {
                    if studio {
                        StudioToolHeading(title: "Appearance", symbol: "rectangle.3.group",
                                          subtitle: "Layout, inspector and sidebar on this Mac")
                    } else {
                        Label("Appearance", systemImage: "rectangle.3.group")
                            .font(.title2.weight(.medium))
                    }
                    ReceiverDeskLayoutPicker()
                        .pickerStyle(.segmented)
                    StudioAppearanceSettings()
                    Text("Switch layouts in open Skywave windows on this Mac. Your connected radios keep running.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .studioToolPanel(studio, padding: 16)
                if !studio { Divider() }
                ActivityHistorySettings()
                    .studioToolPanel(studio, padding: 16)
                if !studio { Divider() }
                openAIHeading
                credentialForm
                Text("Used only when you choose About This Song. OpenAI receives the matched title and artist, and API usage applies. The key stays in this Mac’s Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !studio { Divider() }
                recognitionSettings
                    .studioToolPanel(studio, padding: 16)
            }
            .padding(studio ? 16 : 28)
        }
        .frame(minWidth: 480, idealWidth: 590, minHeight: 450)
        .studioToolWindow()
        .onAppear { store.refreshCredentials() }
        .onDisappear {
            testTask?.cancel()
            testTask = nil
            isTesting = false
            keyDraft = ""
        }
    }

    @ViewBuilder private var openAIHeading: some View {
        if studio {
            StudioToolHeading(title: "OpenAI", symbol: "sparkles", subtitle: "Optional song details")
                .padding(.leading, 4)
        } else { classicOpenAIHeading }
    }

    private var classicOpenAIHeading: some View {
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
        .studioInsetBackground(studio, opacity: 0.3, radius: 10)
    }

    private var recognitionSettings: some View {
        VStack(alignment: .leading, spacing: 13) {
            if studio {
                StudioSectionHeader(title: "Song Identification", symbol: "music.note")
                    .foregroundStyle(StudioDeskColors.highlight)
            } else { Text("Song Identification").font(.headline) }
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

struct ActivityHistorySettings: View {
    @AppStorage(ActivityHistoryPolicy.preferenceKey) private var policy = ActivityHistoryPolicy.automatic
    @AppStorage(ActivityHistoryRetention.preferenceKey) private var retention = ActivityHistoryRetention.quarter
    @State private var shorter: ActivityHistoryRetention?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Activity History", systemImage: "calendar").font(.headline)
                Spacer()
                SkywaveHelpButton(.activityCalendar, compact: true)
            }
            Picker("Activity History", selection: $policy) {
                ForEach(ActivityHistoryPolicy.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            Group {
                switch policy {
                case .automatic:
                    Text("Log live SDR listening, Background Monitoring plans, Scan My Pins, Monitor Band and Signal Discovery.")
                case .monitoringOnly:
                    Text("Log Background Monitoring plans, Scan My Pins, Monitor Band and Signal Discovery. Skip ordinary listening.")
                case .off:
                    Text("Pause scheduled monitors and new calendar entries. Existing history stays available until it expires. Signal Discovery keeps its own reports.")
                }
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true)
            Picker("Keep calendar history", selection: Binding(get: { retention }, set: { value in
                if value.rawValue < retention.rawValue { shorter = value }
                else { retention = value }
            })) {
                ForEach(ActivityHistoryRetention.allCases, id: \.self) { value in
                    Text("\(value.rawValue) days").tag(value)
                }
            }
            .fixedSize()
            .alert("Keep only \(shorter?.rawValue ?? 0) days of history?",
                   isPresented: Binding(get: { shorter != nil }, set: { if !$0 { shorter = nil } }),
                   presenting: shorter) { value in
                Button("Shorten History", role: .destructive) { retention = value }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This permanently removes older calendar and Background Monitoring history. Signal Journal captures, Inbox recordings and archived Signal Discovery reports keep their own settings.")
            }
            Text("History stays on this Mac. Recording audio requires a separate opt-in. Inbox clips have their own storage limit.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
