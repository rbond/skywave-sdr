import SwiftUI
import UIKit
import UserNotifications

@MainActor final class SkywaveRemoteAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        SatellitePassAlerts.shared.start(store: .shared)
        SatelliteWidgetPublisher.shared.start(store: .shared)
        return true
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await SatellitePassAlerts.shared.refresh()
        return [.banner, .list, .sound]
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           [APRSMessageNotifications.category, APRSWatchNotifications.category].contains(response.notification.request.content.categoryIdentifier),
           let source = response.notification.request.content.userInfo["aprsSource"] as? String {
            let origin = (response.notification.request.content.userInfo["aprsOrigin"] as? String).flatMap(APRSMessageOrigin.init(rawValue:)) ?? .bluetooth
            let station = response.notification.request.content.categoryIdentifier == APRSWatchNotifications.category
            await APRSMessageRoute.shared.open(source, origin: origin, destination: station ? .stations : .messages)
            return
        }
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              response.notification.request.content.categoryIdentifier == SatellitePassReminder.category else { return }
        await SatellitePassAlerts.shared.openNotification(savedPassID: response.notification.request.content.userInfo["savedPassID"] as? String)
    }
}

@main
struct SkywaveRemoteApp: App {
    @UIApplicationDelegateAdaptor(SkywaveRemoteAppDelegate.self) private var appDelegate
    @StateObject private var client = RemoteClient()
    @StateObject private var aprsActivity = RemoteAPRSLiveActivity.shared
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            RemoteRootView(client: client)
                .task { client.activate(startDiscovery: false) }
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active { FerriteRadioHub.shared.cancelTuningReviews() }
                    if phase == .active {
                        BBLinkAPRSSession.shared.setForeground(true)
                        aprsActivity.refresh()
                        client.activate(startDiscovery: false); SatellitePassAlerts.shared.refresh()
                        SatelliteWidgetPublisher.shared.refresh()
                    }
                    if phase == .background {
                        FerriteRadioHub.shared.stopAll()
                        client.suspend()
                        BBLinkAPRSSession.shared.setForeground(false)
                        aprsActivity.refresh()
                    }
                    if phase == .inactive { BBLinkAPRSSession.shared.cancelReview(); BBLinkAPRSSession.shared.packetSetup.cancelPreview() }
                }
        }
    }
}
