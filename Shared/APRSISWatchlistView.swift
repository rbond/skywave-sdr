import SwiftUI

@MainActor struct APRSISWatchlistButton: View {
    @ObservedObject var watchlist: APRSISWatchlist
    var addWatchedToFeed: (() throws -> Void)? = nil
    @State private var showing = false
    var body: some View {
        Button("APRS-IS Watchlist", systemImage: "bell.badge") { showing = true }
            .sheet(isPresented: $showing) {
                APRSISWatchlistView(watchlist: watchlist, addWatchedToFeed: addWatchedToFeed)
            }
    }
}

@MainActor struct APRSISWatchStationButton: View {
    @ObservedObject var watchlist: APRSISWatchlist
    let callsign: String
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                do {
                    if watchlist.contains(callsign) { try watchlist.remove(callsign) } else { try watchlist.add(callsign) }
                    error = nil
                } catch { self.error = error.localizedDescription }
            } label: {
                Label {
                    Text(watchlist.contains(callsign) ? "Stop Watching \(callsign) on APRS-IS" : "Watch \(callsign) on APRS-IS")
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: watchlist.contains(callsign) ? "bell.slash" : "bell.badge")
                }
            }
            .accessibilityLabel(watchlist.contains(callsign) ? "Stop watching \(callsign) on APRS-IS" : "Watch \(callsign) on APRS-IS")
            .disabled(!watchlist.writable || (try? APRSISCallsign.normalized(callsign)) == nil)
            if watchlist.contains(callsign), !watchlist.settings.enabled {
                Text("Saved to the APRS-IS watchlist. Enable alerts in APRS-IS Watchlist.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.orange) }
        }
    }
}

@MainActor struct APRSISWatchlistView: View {
    @ObservedObject var watchlist: APRSISWatchlist
    var addWatchedToFeed: (() throws -> Void)? = nil
    @State private var callsign = ""
    @State private var search = ""
    @State private var error: String?
    @State private var notice: String?
    @State private var reset = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Internet activity alerts") {
                    Toggle("Enable APRS-IS alerts", isOn: Binding(get: { watchlist.settings.enabled }, set: { enabled in
                        Task { await watchlist.setEnabled(enabled) }
                    })).disabled(!watchlist.writable || watchlist.requestingPermission)
                    if watchlist.requestingPermission { ProgressView("Checking notification permission…") }
                    Picker("Alert again after quiet", selection: Binding(get: { watchlist.settings.quietMinutes }, set: { value in
                        perform { try watchlist.setQuietMinutes(value) }
                    })) {
                        ForEach(APRSISWatchlist.quietChoices, id: \.self) { Text("\($0) minutes").tag($0) }
                    }.disabled(!watchlist.writable)
                    Text("Alert on the first live Internet packet from a watched callsign, then when it returns after a quiet interval. Repeated packets update last seen without repeated alerts.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Exact source callsign/SSID only. Object names, relay-path callsigns and wrapped origins do not match. Internet sightings stay separate from RF watchlists.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let issue = watchlist.loadIssue {
                        Text(issue).foregroundStyle(.orange)
                        Button("Reset Unreadable APRS-IS Watchlist…", role: .destructive) { reset = true }
                    }
                    if let notice = watchlist.notificationNotice { Text(notice).foregroundStyle(.orange) }
                    if let error { Text(error).foregroundStyle(.orange) }
                    if let notice { Text(notice).foregroundStyle(.secondary) }
                }
                Section("Add a station") {
                    TextField("Callsign / SSID", text: $callsign).autocorrectionDisabled()
                        .accessibilityLabel("Exact APRS-IS source callsign and suffix")
                    Button("Add to APRS-IS Watchlist") {
                        perform { try watchlist.add(callsign); callsign = "" }
                    }.disabled(!watchlist.writable || watchlist.settings.callsigns.count >= APRSISWatchlist.maximumStations
                        || (try? APRSISCallsign.normalized(callsign)) == nil)
                    if let addWatchedToFeed {
                        Button("Add Watched Callsigns to Feed Settings", systemImage: "line.3.horizontal.decrease.circle") {
                            perform {
                                try addWatchedToFeed()
                                notice = "Added to feed settings. Choose Apply Feed while connected or Connect when ready."
                            }
                        }.disabled(!watchlist.writable || watchlist.settings.callsigns.isEmpty)
                        Text("Watching does not change the feed automatically. The feed supports up to 32 exact callsigns, including any already in its settings.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("\(watchlist.settings.callsigns.count)/100 watched stations") {
                    TextField("Find a watched callsign", text: $search)
                    ForEach(watchlist.settings.callsigns.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { call in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(call).font(.headline)
                                if let date = watchlist.lastSeen[call] {
                                    Text("Last seen on APRS-IS: \(date.formatted())").font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Text("Not seen in this app run").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 8)
                            Button("Remove", role: .destructive) { perform { try watchlist.remove(call) } }
                                .disabled(!watchlist.writable).accessibilityLabel("Stop watching \(call) on APRS-IS")
                        }
                    }
                    if watchlist.settings.callsigns.isEmpty {
                        Text("Add a callsign here or use Watch on APRS-IS in station details.").foregroundStyle(.secondary)
                    }
                }
                Section("Recent alert attempts · this app run") {
                    ForEach(watchlist.recent) { alert in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(alert.callsign).font(.headline)
                            Text(APRSISWatchNotifications.summary(alert)).font(.caption)
                            Text(alert.receivedAt.formatted()).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if watchlist.recent.isEmpty { Text("No APRS-IS alerts yet.").foregroundStyle(.secondary) }
                    Text("Last seen records live Internet arrivals while this app is running, including with alerts off. History, samples and Through Mac snapshots do not create sightings. Observations reset on app restart; enabling alerts starts a new first-sighting window. Lists stay on this device.")
                        .font(.caption).foregroundStyle(.secondary)
                    #if os(iOS)
                    Text("Direct APRS-IS reception must be connected with Skywave in the foreground. Backgrounding stops the feed; returning requires Connect. Background push delivery is a separate roadmap feature.")
                        .font(.caption).foregroundStyle(.secondary)
                    #else
                    Text("Skywave and its APRS-IS connection must be running. Sleep or disconnect stops sightings. Quiet can include disconnected time; it does not establish that a station went offline.")
                        .font(.caption).foregroundStyle(.secondary)
                    #endif
                    Text("System notification settings may silence alerts. The recent list records alert attempts, not proof that a notification was displayed.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .studioDetailPage("APRS-IS Watchlist", symbol: "star", subtitle: "Internet station alerts and feed selection")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Replace the unreadable APRS-IS watchlist?", isPresented: $reset, titleVisibility: .visible) {
                Button("Reset APRS-IS Watchlist with Alerts Off", role: .destructive) {
                    perform { try watchlist.resetUnreadable() }
                }
            } message: { Text("RF watchlists, feed settings, favorites, station history and messages are kept.") }
        }
        #if os(macOS)
        .frame(minWidth: 540, idealWidth: 650, minHeight: 600)
        #endif
    }

    private func perform(_ action: () throws -> Void) {
        error = nil; notice = nil
        do { try action() } catch { self.error = error.localizedDescription }
    }
}
