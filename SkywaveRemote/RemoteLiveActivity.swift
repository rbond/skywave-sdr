import ActivityKit
import Combine
import Foundation

/// Owns one activity for this phone's live Radio audio. ActivityKit writes run
/// serially, outside the audio worker; unchanged status refreshes at most every
/// 30 seconds with a real status timestamp. Display freshness lasts two minutes
/// from that evidence; it is not a connection timeout.
@MainActor final class RemoteLiveActivity: ObservableObject {
    @Published private(set) var notice: String?
    private(set) var sessionID: UUID?
    private var activity: Activity<SkywaveRadioActivity>?
    private var desired: RadioActivityState?
    private var published: RadioActivityState?
    private var publishedAt = Date.distantPast
    private var dismissed = false
    private var pendingEnds: [Activity<SkywaveRadioActivity>] = []
    private var writer: Task<Void, Never>?
    private var observer: Task<Void, Never>?
    private let now: () -> Date
    private var wasForeground = false
    private var forceRefresh = false

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
        // A cold launch cannot still own an audible stream. Retire leftovers
        // from termination instead of presenting yesterday's radio as live.
        pendingEnds = Activity<SkywaveRadioActivity>.activities
        drain()
    }

    func refresh(_ state: RadioActivityState?, canStart: Bool, enabled: Bool) {
        if canStart && !wasForeground { forceRefresh = true }
        wasForeground = canStart
        desired = enabled ? state : nil
        if desired == nil {
            observer?.cancel(); observer = nil
            if let activity { pendingEnds.append(activity) }
            activity = nil; sessionID = nil; published = nil; dismissed = false
            if notice != nil { notice = nil }
        } else {
            if sessionID == nil { sessionID = UUID() }
            if let activity, activity.activityState == .dismissed || activity.activityState == .ended {
                self.activity = nil; dismissed = true
            }
            if activity == nil, !dismissed, canStart, let sessionID, let desired, RadioActivityFreshness.recent(desired, at: now()) {
                guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                    notice = "Live Activities are disabled. Allow them for Skywave Remote in iPhone Settings."
                    drain(); return
                }
                do {
                    let next = try Activity.request(attributes: SkywaveRadioActivity(sessionID: sessionID),
                        content: ActivityContent(state: desired, staleDate: RadioActivityFreshness.staleDate(for: desired)), pushType: nil)
                    activity = next; published = desired; publishedAt = now(); forceRefresh = false; notice = nil
                    observer?.cancel()
                    observer = Task { [weak self] in
                        for await state in next.activityStateUpdates {
                            guard !Task.isCancelled, let self, self.activity?.id == next.id else { return }
                            if state == .dismissed || state == .ended {
                                self.activity = nil; self.dismissed = true
                                self.notice = "Live Activity ended. Restart Live Audio to show it again."
                                return
                            }
                        }
                    }
                } catch {
                    dismissed = true
                    notice = "Couldn’t show the Live Activity. Audio continues normally."
                }
            }
        }
        drain()
    }

    private func drain() {
        guard writer == nil else { return }
        writer = Task { [weak self] in
            guard let self else { return }
            while true {
                if !pendingEnds.isEmpty {
                    let old = pendingEnds.removeFirst()
                    await old.end(nil, dismissalPolicy: .immediate)
                    continue
                }
                guard let activity, let desired,
                      RadioActivityFreshness.shouldPublish(desired, after: published, publishedAt: publishedAt,
                          now: now(), force: forceRefresh) else { break }
                published = desired; publishedAt = now(); forceRefresh = false
                await activity.update(ActivityContent(state: desired, staleDate: RadioActivityFreshness.staleDate(for: desired)))
            }
            writer = nil
        }
    }
}

import SwiftUI

struct RemoteLiveActivityNotice: View {
    @ObservedObject var activity: RemoteLiveActivity
    var body: some View {
        if let notice = activity.notice {
            Text(notice).font(.caption).foregroundStyle(.secondary)
        }
    }
}
