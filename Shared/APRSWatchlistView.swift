import SwiftUI

@MainActor struct APRSWatchlistButton: View {
    @ObservedObject var watchlist: APRSWatchlist
    @State private var showing = false
    var body: some View {
        Button("Watchlist", systemImage: "bell.badge") { showing = true }
            .sheet(isPresented: $showing) { APRSWatchlistView(watchlist: watchlist) }
    }
}

@MainActor struct APRSWatchStationButton: View {
    @ObservedObject var watchlist: APRSWatchlist
    let callsign: String
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(watchlist.contains(callsign) ? "Stop Watching \(callsign)" : "Watch \(callsign)", systemImage: watchlist.contains(callsign) ? "bell.slash" : "bell.badge") {
                do {
                    if watchlist.contains(callsign) { try watchlist.remove(callsign) } else { try watchlist.add(callsign) }
                    error = nil
                } catch { self.error = error.localizedDescription }
            }.disabled(!watchlist.writable || (try? APRSOutboundPacket.messageRecipient(callsign)) == nil)
            if watchlist.contains(callsign), !watchlist.settings.enabled {
                Text("Saved to watchlist. Enable alerts in Stations → Watchlist.").font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.orange) }
        }
    }
}

@MainActor struct APRSWatchlistView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var watchlist: APRSWatchlist
    @ObservedObject var library: APRSMessageLibrary
    @State private var callsign = ""
    @State private var search = ""
    @State private var error: String?
    @State private var reset = false
    @Environment(\.dismiss) private var dismiss
    init(watchlist: APRSWatchlist, library: APRSMessageLibrary? = nil) {
        self.watchlist = watchlist; self.library = library ?? .shared
    }
    private func add(_ value: String) {
        do { try watchlist.add(value); callsign = ""; error = nil }
        catch { self.error = error.localizedDescription }
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Station watchlist alerts") {
                    Toggle("Enable watchlist alerts", isOn: Binding(get: { watchlist.settings.enabled }, set: { enabled in
                        Task { await watchlist.setEnabled(enabled) }
                    })).disabled(!watchlist.writable || watchlist.requestingPermission)
                    if watchlist.requestingPermission { ProgressView("Checking notification permission…") }
                    Picker("Alert again after quiet", selection: Binding(get: { watchlist.settings.quietMinutes }, set: { value in
                        do { try watchlist.setQuietMinutes(value); error = nil } catch { self.error = error.localizedDescription }
                    })) {
                        ForEach(APRSWatchlist.quietChoices, id: \.self) { Text("\($0) minutes").tag($0) }
                    }.disabled(!watchlist.writable)
                    Text("Alerts on the first live packet from a watched callsign, then after a quiet interval with no packets from it. Repeated packets keep it active without repeated alerts. Nothing is transmitted.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Exact source callsign/SSID only. Relays may carry the packet; this does not prove direct RF reach. Object names, relay-path callsigns and wrapped origins do not match. Favorites and contacts do not automatically enable watching.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let notice = watchlist.notificationNotice { Text(notice).foregroundStyle(.orange) }
                    if let issue = watchlist.loadIssue {
                        Text(issue).foregroundStyle(.orange)
                        Button("Reset Unreadable Watchlist…", role: .destructive) { reset = true }
                    }
                    if let error { Text(error).foregroundStyle(.orange) }
                }
                Section("Add a station") {
                    TextField("Callsign / SSID", text: $callsign).autocorrectionDisabled()
                    HStack {
                        Button("Add to Watchlist") { add(callsign) }
                            .disabled(!watchlist.writable || watchlist.settings.callsigns.count >= 100 || (try? APRSOutboundPacket.messageRecipient(callsign)) == nil)
                        Menu("From Contacts") {
                            ForEach(library.matchingContacts()) { contact in Button(contact.label) { add(contact.callsign) } }
                            if library.contacts.isEmpty { Text("Save APRS contacts in Messages first") }
                        }.disabled(!watchlist.writable || watchlist.settings.callsigns.count >= 100)
                    }
                }
                Section("\(watchlist.settings.callsigns.count)/100 watched stations") {
                    TextField("Find a watched callsign or contact", text: $search)
                    ForEach(watchlist.settings.callsigns.filter { search.isEmpty || (library.contact(for: $0)?.label ?? $0).localizedCaseInsensitiveContains(search) }, id: \.self) { call in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(library.contact(for: call)?.label ?? call).font(.headline)
                                if let date = watchlist.lastHeard[call] { Text("Observed \(date.formatted())").font(.caption).foregroundStyle(.secondary) }
                                else { Text(watchlist.settings.enabled ? "Waiting for a live packet" : "Alerts off").font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Button("Remove", role: .destructive) {
                                do { try watchlist.remove(call); error = nil } catch { self.error = error.localizedDescription }
                            }.disabled(!watchlist.writable).accessibilityLabel("Stop watching \(call)")
                        }
                    }
                    if watchlist.settings.callsigns.isEmpty { Text("Add a callsign here or use Watch in station details.").foregroundStyle(.secondary) }
                }
                Section("Recent alert attempts · this app run") {
                    ForEach(watchlist.recent) { alert in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(alert.callsign).font(.headline)
                            Text(alert.summary).font(.caption)
                            Text(alert.receivedAt.formatted()).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if watchlist.recent.isEmpty { Text("No watchlist alerts yet.").foregroundStyle(.secondary) }
                    Text("Saved history and samples never alert. Observations reset when this app restarts or alerts are switched off/on; the next live packet may alert again. The Mac shares one list across Bluetooth, USB and SDR. The phone keeps its own list for B.B. Link. Lists do not sync.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Reception must be running. Quiet can include time disconnected; there are no offline or missing-station alarms. iOS controls background delivery, and force-quitting stops reception. System notification settings may silence alerts.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .studioDetailPage("Station Watchlist", symbol: "bell.badge",
                subtitle: "\(watchlist.settings.callsigns.count) watched · Alerts \(watchlist.settings.enabled ? "on" : "off")",
                onDone: { dismiss() })
            .toolbar {
                if !studio { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
            .confirmationDialog("Replace the unreadable watchlist?", isPresented: $reset, titleVisibility: .visible) {
                Button("Reset Watchlist with Alerts Off", role: .destructive) {
                    do { try watchlist.resetUnreadable(); error = nil } catch { self.error = error.localizedDescription }
                }
            } message: { Text("Contacts, favorites, station history and messages are kept.") }
        }
        #if os(macOS)
        .frame(minWidth: 580, idealWidth: 650, minHeight: 600)
        #endif
    }
}
