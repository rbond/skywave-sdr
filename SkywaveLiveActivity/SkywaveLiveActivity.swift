import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct SkywaveLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        SkywaveRadioWidget()
        SkywaveAPRSWidget()
        SatelliteSavedPassesWidget()
        if #available(iOS 18.0, *) {
            OpenSkywaveControl()
        }
    }
}

struct SkywaveRadioWidget: Widget {
    private var accent: Color { PhoneGlanceStyle.studio ? PhoneGlanceStyle.accent : .cyan }
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SkywaveRadioActivity.self) { context in
            RadioActivityCard(state: context.state, stale: context.isStale, sessionID: context.attributes.sessionID)
                .padding(16)
                .activityBackgroundTint(PhoneGlanceStyle.studio ? PhoneGlanceStyle.canvas : Color(red: 0.025, green: 0.06, blue: 0.09))
                .activitySystemActionForegroundColor(accent)
                .widgetURL(URL(string: "skywave-remote://radio"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("Skywave", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(accent)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    RadioActivityBadge(stale: context.isStale, receiving: context.state.receiving)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    RadioActivityDetails(state: context.state, stale: context.isStale, sessionID: context.attributes.sessionID)
                }
            } compactLeading: {
                Image(systemName: context.isStale ? "clock.arrow.circlepath" : "antenna.radiowaves.left.and.right")
                    .foregroundStyle(context.isStale ? .gray : accent)
                    .accessibilityLabel(context.isStale ? "Skywave display update delayed" : "Skywave live radio")
            } compactTrailing: {
                RadioActivityCompactFrequency(state: context.state, stale: context.isStale)
            } minimal: {
                Image(systemName: context.isStale ? "clock.arrow.circlepath" : "antenna.radiowaves.left.and.right")
                    .foregroundStyle(context.isStale ? .gray : accent)
                    .accessibilityLabel(context.isStale ? "Skywave display update delayed" : "Skywave live radio")
            }
            .widgetURL(URL(string: "skywave-remote://radio"))
            .keylineTint(context.isStale ? .gray : accent)
        }
    }
}

struct RadioActivityCard: View {
    private var accent: Color {
        #if os(iOS)
        PhoneGlanceStyle.studio ? PhoneGlanceStyle.accent : .cyan
        #else
        .cyan
        #endif
    }
    let state: RadioActivityState
    let stale: Bool
    let sessionID: UUID
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Skywave Remote", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.caption.weight(.semibold)).foregroundStyle(accent)
                Spacer()
                RadioActivityBadge(stale: stale, receiving: state.receiving)
            }
            RadioActivityDetails(state: state, stale: stale, sessionID: sessionID)
        }
        .foregroundStyle(.white)
    }
}

struct RadioActivityDetails: View {
    let state: RadioActivityState
    let stale: Bool
    let sessionID: UUID
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(state.frequencyLabel).font(.system(.title2, design: .rounded).weight(.semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(state.receiver).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text(state.mode + " · " + state.mac).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button(intent: PauseSkywaveAudioIntent(sessionID: sessionID)) {
                    Label("Pause", systemImage: "pause.fill")
                        .font(.caption.weight(.semibold)).padding(.vertical, 5)
                }
                .buttonStyle(.bordered).tint(.cyan)
                .accessibilityLabel("Pause audio on this iPhone")
            }
            if stale {
                Text("Display update delayed · open Skywave to refresh").font(.caption2).foregroundStyle(.white.opacity(0.7))
            } else if let confirmed = state.confirmedAt {
                HStack(spacing: 3) {
                    Text("Updated")
                    Text(confirmed, style: .relative)
                    Text("ago")
                }.font(.caption2).foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(.top, 2)
    }
}

struct RadioActivityBadge: View {
    let stale: Bool
    let receiving: Bool
    var body: some View {
        Text(stale ? "DELAYED" : receiving ? "LIVE" : "BUFFERING")
            .font(.system(.caption2, design: .rounded).weight(.bold))
            .foregroundStyle(stale ? .gray : receiving ? .cyan : .orange)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background((stale ? Color.gray : receiving ? Color.cyan : Color.orange).opacity(0.14), in: Capsule())
    }
}

struct RadioActivityCompactFrequency: View {
    let state: RadioActivityState
    let stale: Bool
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                value
                unit
            }.fixedSize()
            VStack(alignment: .trailing, spacing: 0) {
                value
                unit
            }.fixedSize()
            // The system can reduce an island region to 28 points, such as
            // in landscape. Preserve identification instead of clipping digits.
            Image(systemName: "antenna.radiowaves.left.and.right")
        }
        .foregroundStyle(stale ? .gray : .cyan)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.frequencyLabel)
    }
    private var value: some View {
        Text(state.compactFrequency).font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
    }
    private var unit: some View {
        Text(state.compactUnit).font(.system(size: 8, weight: .medium))
    }
}
