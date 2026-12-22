import SwiftUI
import EventKit
import Combine

struct NetScheduleView: View {
    private enum Span: String, CaseIterable {
        case agenda = "Upcoming", week = "Week", month = "Month"
        var component: Calendar.Component { self == .month ? .month : .weekOfYear }
    }
    private struct Request: Equatable {
        let calendar: String?
        let interval: DateInterval
        let revision: Int
    }

    let session: RadioSession
    @State private var reader: any NetScheduleReading
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    @AppStorage("NetSchedule.Calendar") private var preferred: String?
    @State private var authorization = EKAuthorizationStatus.notDetermined
    @State private var requesting = false
    @State private var error: String?
    @State private var snapshot: NetScheduleSnapshot?
    @State private var loadedInterval: DateInterval?
    @State private var revision = 0
    @State private var span = Span.agenda
    @State private var anchor = Date.now
    @State private var now = Date.now
    @State private var filter: NetDestination.Kind?
    @State private var query = ""
    @State private var selection: NetOccurrence.ID?

    init(session: RadioSession, reader: any NetScheduleReading = NetCalendarReader()) {
        self.session = session
        _reader = State(initialValue: reader)
    }

    private var studio: Bool { layout == .studio }
    private var interval: DateInterval {
        let calendar = Calendar.current
        if span != .agenda, let period = calendar.dateInterval(of: span.component, for: anchor) { return period }
        let today = calendar.startOfDay(for: now)
        return DateInterval(start: today, end: calendar.date(byAdding: .day, value: 14, to: today)!)
    }

    private var request: Request { Request(calendar: preferred, interval: interval, revision: revision) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading
            if authorization == .fullAccess {
                if let snapshot {
                    if snapshot.selected != nil {
                        toolbar
                        if loadedInterval == interval {
                            agenda(snapshot.events)
                        } else {
                            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        ContentUnavailableView("Choose a Calendar", systemImage: "calendar",
                            description: Text("Select a calendar above to show its events. Skywave remembers your choice on this Mac."))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            } else { permission.frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .padding(studio ? 14 : 20)
        .frame(minWidth: 880, minHeight: 540)
        .task(id: request) { await refresh(request) }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)) { _ in revision += 1 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            now = .now
            revision += 1
        }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { now = $0 }
        .studioToolWindow()
    }

    private var heading: some View {
        HStack {
            if studio {
                StudioToolHeading(title: "Net Schedule", symbol: "calendar.badge.clock", subtitle: "Apple Calendar · Read only")
            } else {
                Label("Net Schedule", systemImage: "calendar.badge.clock").font(.title2.bold())
                Text("Apple Calendar · Read only").foregroundStyle(.secondary)
            }
            Spacer()
            if let snapshot, authorization == .fullAccess {
                Picker("Calendar", selection: Binding(get: { snapshot.selected ?? "" }, set: { id in
                    preferred = id
                    self.snapshot = nil
                    selection = nil
                    query = ""
                    filter = nil
                    revision += 1
                })) {
                    Text("No calendar").tag("")
                    ForEach(snapshot.calendars) { calendar in
                        Text("\(calendar.title) · \(calendar.account)").tag(calendar.id)
                    }
                }
                .frame(maxWidth: 330)
                Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }
                    .labelStyle(.iconOnly).help("Refresh schedule")
            }
        }
    }

    private var permission: some View {
        let blocked = authorization == .denied || authorization == .restricted
        return ContentUnavailableView {
            Label(blocked ? "Calendar Access Unavailable" : "Connect Apple Calendar", systemImage: "calendar.badge.clock")
        } description: {
            Text("macOS requires Full Access to read events. Skywave only reads the selected calendar and never changes events. If one calendar is named Radio, it’s selected by default.")
                .frame(maxWidth: 420)
        } actions: {
            if blocked {
                Button("Open Calendar Privacy Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                        NSWorkspace.shared.open(url)
                    }
                }
            } else {
                Button("Connect Apple Calendar") {
                    requesting = true
                    error = nil
                    Task {
                        defer { requesting = false; revision += 1 }
                        do { try await reader.requestAccess() }
                        catch { self.error = error.localizedDescription }
                    }
                }
                .buttonStyle(.borderedProminent).disabled(requesting)
            }
            if let error { Text(error).foregroundStyle(.orange) }
        }
    }

    private func refresh(_ request: Request) async {
        authorization = reader.authorization()
        guard authorization == .fullAccess else { snapshot = nil; selection = nil; return }
        let result = await reader.read(preferred: request.calendar, interval: request.interval)
        guard !Task.isCancelled, self.request == request else { return }
        authorization = reader.authorization()
        snapshot = authorization == .fullAccess ? result : nil
        loadedInterval = request.interval
        if preferred == nil, let id = snapshot?.selected { preferred = id }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Picker("Date range", selection: $span) {
                ForEach(Span.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 230)
            if span == .agenda {
                Text("Next 14 days").foregroundStyle(.secondary)
            } else {
                Button("Previous", systemImage: "chevron.left") { step(-1) }.labelStyle(.iconOnly).help("Previous \(span.rawValue.lowercased())")
                DatePicker("Jump to date", selection: $anchor, displayedComponents: .date).labelsHidden()
                Button("Next", systemImage: "chevron.right") { step(1) }.labelStyle(.iconOnly).help("Next \(span.rawValue.lowercased())")
                Button("Today") { anchor = now }
            }
            Spacer()
            Picker("Category", selection: $filter) {
                Text("All events").tag(nil as NetDestination.Kind?)
                ForEach(NetDestination.Kind.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
            }.labelsHidden().frame(width: 125)
            TextField("Search nets or locations", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 200)
        }
        .studioToolPanel(studio)
        .onChange(of: interval) { _, _ in selection = nil }
    }

    private func step(_ amount: Int) {
        anchor = Calendar.current.date(byAdding: span.component, value: amount, to: anchor) ?? anchor
    }

    @ViewBuilder private func agenda(_ events: [NetOccurrence]) -> some View {
        let visible = events.filter {
            (span != .agenda || $0.end > now) && (filter == nil || filter == $0.destination.kind)
                && (query.isEmpty || $0.title.localizedStandardContains(query) || $0.location.localizedStandardContains(query))
        }
        let groups = Dictionary(grouping: visible) { Calendar.current.startOfDay(for: $0.start) }
        let selected = visible.first { $0.id == selection } ?? visible.first
        if let selected {
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 0) {
                    HStack {
                        Text(visible.count == 1 ? "1 event" : "\(visible.count) events").fontWeight(.medium)
                        Spacer()
                        Text("Local time · \(TimeZone.current.abbreviation() ?? TimeZone.current.identifier)")
                    }
                    .font(.callout).foregroundStyle(.secondary).padding(12)
                    Divider()
                    List(selection: Binding(get: { Optional(selected.id) }, set: { selection = $0 })) {
                        ForEach(groups.keys.sorted(), id: \.self) { day in
                            Section(day.formatted(.dateTime.weekday(.wide).month(.wide).day())) {
                                ForEach(groups[day] ?? []) { event in row(event).tag(event.id) }
                            }
                        }
                    }
                    .listStyle(.inset).scrollContentBackground(.hidden)
                }
                .studioInsetBackground(studio, opacity: 0.22)
                NetScheduleDetail(session: session, event: selected, now: now)
                    .id(selected.id)
                    .frame(width: 330)
                    .studioInsetBackground(studio, opacity: 0.35)
            }
        } else {
            ContentUnavailableView("No Matching Events", systemImage: "calendar",
                description: Text("Try a different date range, calendar or search."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func row(_ event: NetOccurrence) -> some View {
        HStack(spacing: 12) {
            Text(event.allDay ? "All day" : event.start.formatted(date: .omitted, time: .shortened))
                .font(.callout.monospacedDigit()).frame(width: 76, alignment: .trailing)
            Image(systemName: event.destination.kind.symbol).frame(width: 20)
                .accessibilityLabel(event.destination.kind.rawValue)
            VStack(alignment: .leading, spacing: 4) {
                Text(event.title).fontWeight(.medium)
                if !event.location.isEmpty {
                    Text(verbatim: event.location).font(.callout).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if event.isLive(at: now) {
                Label("Now", systemImage: "circle.fill").font(.caption.bold())
            }
        }
        .padding(.vertical, 5).contentShape(Rectangle())
    }
}
