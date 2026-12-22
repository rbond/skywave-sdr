import SwiftUI

struct BackgroundMonitorRequest: Equatable {
    // Two consecutive Manage Plan actions may target the same receiver.
    let id = UUID()
    var planID: UUID?
    var receiverID: String?
    var tab: BackgroundMonitoringWorkspace.Tab = .plans
    var runID: UUID?
    var morning: String?
    var draft: ActivityMonitorPlan?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

struct BackgroundMonitoringWorkspace: View {
    enum Tab: String, CaseIterable {
        case plans = "Plans", live = "Live", history = "History", morning = "Morning"
    }

    let session: RadioSession
    @ObservedObject private var manager: ActivityMonitorManager
    @State private var tab: Tab
    @StateObject private var training = DiscoveryTrainingPresentation()
    @State private var review: BackgroundMonitorRequest?
    @State private var destination: BackgroundMonitorRequest?
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    @AppStorage(ActivityHistoryRetention.preferenceKey) private var retention = ActivityHistoryRetention.quarter
    private var studio: Bool { layout == .studio }

    init(session: RadioSession, tab: Tab = .plans) {
        self.session = session
        manager = session.activityMonitors
        _tab = State(initialValue: tab)
    }

    private var subtitle: String {
        let enabled = manager.plans.filter(\.enabled).count
        let running = manager.running.count
        let desk = session.discoveryFleet.timedHunts.count
        return "\(running + desk) running · \(max(0, enabled - running)) waiting · \(manager.plans.count) saved"
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 16) {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    if studio {
                        StudioToolHeading(title: "Background Monitoring", symbol: "waveform.badge.magnifyingglass",
                                          subtitle: subtitle)
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("Background Monitoring", systemImage: "waveform.badge.magnifyingglass").font(.title2.bold())
                            Text(subtitle).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                if tab == .plans {
                    DiscoveryPlanMenu(session: session)
                } else if tab == .live {
                    SkywaveHelpButton(.monitorLive)
                } else if tab == .history {
                    SkywaveHelpButton(.monitorHistory)
                }
                Picker("Monitoring view", selection: Binding(get: { tab }, set: { next in
                    review = nil
                    tab = next
                })) {
                    ForEach(Tab.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 314)
            }
            if let issue = manager.captureIssue {
                HStack {
                    Label(issue, systemImage: "exclamationmark.triangle").lineLimit(2).help(issue)
                    Spacer()
                    Button("Dismiss") { manager.clearCaptureIssue() }
                }.font(.callout).foregroundStyle(.orange)
            }
            Divider()
            // Keep the draft and its scroll position while checking Live or History.
            ZStack(alignment: .topLeading) {
                ActivityMonitoringView(session: session, request: destination)
                    .opacity(tab == .plans ? 1 : 0)
                    .disabled(tab != .plans).allowsHitTesting(tab == .plans).accessibilityHidden(tab != .plans)
                if tab == .live {
                    BackgroundMonitorLive(session: session) { id in
                        manager.request = .init(planID: id)
                    }
                } else if tab == .history {
                    BackgroundMonitorHistory(session: session, selection: review?.runID)
                        .id(review?.id)
                } else if tab == .morning {
                    CombinedMorningView(session: session, fleet: session.discoveryFleet,
                                        morning: review?.morning ?? "", embedded: true)
                        .id(review?.id)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(16)
        .frame(minWidth: 900, minHeight: 620)
        .onChange(of: manager.request, initial: true) { _, request in
            guard let request else { return }
            tab = request.tab
            if tab == .plans { destination = request }
            else { review = request }
            manager.request = nil
        }
        .onChange(of: retention) { _, _ in manager.history.prune() }
        .sheet(item: $training.request, onDismiss: { training.dismissed() }) { request in
            DiscoveryTrainingSheet(session: session, fleet: session.discoveryFleet, request: request)
        }
        .environmentObject(training)
        .environment(\.guidedTuning, GuidedTuning(session: session, fleet: session.discoveryFleet))
        .studioToolWindow()
    }
}
