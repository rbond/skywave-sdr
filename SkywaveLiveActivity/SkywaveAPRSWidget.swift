import ActivityKit
import SwiftUI
import WidgetKit

struct SkywaveAPRSWidget: Widget {
    private var accent: Color { PhoneGlanceStyle.studio ? PhoneGlanceStyle.accent : .mint }
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SkywaveAPRSActivity.self) { context in
            APRSActivityCard(state: context.state, stale: context.isStale)
                .activityBackgroundTint(PhoneGlanceStyle.studio ? PhoneGlanceStyle.canvas : Color(red: 0.025, green: 0.075, blue: 0.12))
                .activitySystemActionForegroundColor(accent)
                .widgetURL(URL(string: "skywave-remote://aprs"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 7) {
                        APRSActivityRadar(stale: context.isStale).frame(width: 23, height: 23).accessibilityHidden(true)
                        Text("APRS").font(.system(.headline, design: .rounded).weight(.bold)).foregroundStyle(accent)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    APRSActivityBadge(state: context.state, stale: context.isStale)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        APRSActivityMetrics(state: context.state)
                        if let tuning = context.state.tuning { APRSActivityTuningRow(tuning: tuning) }
                        APRSActivityLastHeard(state: context.state, stale: context.isStale)
                    }.padding(.top, 5)
                }
            } compactLeading: {
                Text("APRS").font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(context.isStale ? .orange : accent)
            } compactTrailing: {
                APRSActivityCompact(state: context.state, stale: context.isStale)
            } minimal: {
                Image(systemName: context.isStale ? "clock.badge.exclamationmark" : "dot.radiowaves.left.and.right")
                    .foregroundStyle(context.isStale ? .orange : accent).accessibilityLabel("Skywave APRS")
            }
            .keylineTint(accent)
            .widgetURL(URL(string: "skywave-remote://aprs"))
        }
    }
}
