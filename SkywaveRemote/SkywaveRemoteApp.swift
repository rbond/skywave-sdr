import SwiftUI
import UIKit
import UserNotifications

@MainActor final class SkywaveRemoteAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Toolbar menus share the exact semantic color used by inactive tabs.
        UITabBar.appearance().unselectedItemTintColor = .secondaryLabel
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
           response.notification.request.content.categoryIdentifier == APRSISWatchNotifications.category,
           let source = response.notification.request.content.userInfo["aprsSource"] as? String {
            await APRSISActivityRoute.shared.open(source)
            return
        }
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           [APRSMessageNotifications.category, APRSWatchNotifications.category].contains(response.notification.request.content.categoryIdentifier),
           let source = response.notification.request.content.userInfo["aprsSource"] as? String {
            let origin = (response.notification.request.content.userInfo["aprsOrigin"] as? String).flatMap(APRSMessageOrigin.init(rawValue:)) ?? .bluetooth
            let station = response.notification.request.content.categoryIdentifier == APRSWatchNotifications.category
            let radioID = (response.notification.request.content.userInfo["aprsRadioID"] as? String).flatMap(UUID.init(uuidString:))
            await APRSMessageRoute.shared.open(source, origin: origin, destination: station ? .stations : .messages, radioID: radioID)
            return
        }
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              response.notification.request.content.categoryIdentifier == SatellitePassReminder.category else { return }
        await SatellitePassAlerts.shared.openNotification(savedPassID: response.notification.request.content.userInfo["savedPassID"] as? String)
    }
    func applicationWillTerminate(_ application: UIApplication) {
        APRSOfflineMapStore.shared.setForeground(false)
        PhoneAPRSISService.shared.setForeground(false)
        RadtelAPRSManager.shared.stopAll()
    }
}

@main
struct SkywaveRemoteApp: App {
    @UIApplicationDelegateAdaptor(SkywaveRemoteAppDelegate.self) private var appDelegate
    @StateObject private var client = RemoteClient()
    @StateObject private var aprsActivity = RemoteAPRSLiveActivity.shared
    @Environment(\.scenePhase) private var appPhase

    var body: some Scene {
        WindowGroup {
            RemoteRootView(client: client)
                .task { client.activate(startDiscovery: false) }
                .modifier(PhoneLifecycle(client: client, aprsActivity: aprsActivity, appPhase: appPhase))
        }
    }
}

// Read the phone window's phase. The aggregate App phase can remain active
// while only CarPlay is visible, which must never extend radio permissions.
private struct PhoneLifecycle: ViewModifier {
    let client: RemoteClient
    let aprsActivity: RemoteAPRSLiveActivity
    let appPhase: ScenePhase
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        // Preserve the aggregate phase across multiple iPad windows.
        let phase = UIDevice.current.userInterfaceIdiom == .phone ? scenePhase : appPhase
        content
            .onChange(of: phase) { _, phase in
                if phase != .active { FerriteRadioHub.shared.cancelTuningReviews() }
                if phase == .active {
                    APRSOfflineMapStore.shared.setForeground(true)
                    PhoneAPRSISService.shared.setForeground(true)
                    RadtelAPRSManager.shared.setForeground(true)
                    BBLinkAPRSSession.shared.setForeground(true)
                    aprsActivity.refresh()
                    client.activate(startDiscovery: false); SatellitePassAlerts.shared.refresh()
                    SatelliteWidgetPublisher.shared.refresh()
                }
                if phase == .background {
                    APRSOfflineMapStore.shared.setForeground(false)
                    PhoneAPRSISService.shared.setForeground(false)
                    RadtelAPRSManager.shared.setForeground(false)
                    FerriteRadioHub.shared.stopAll()
                    client.suspend()
                    BBLinkAPRSSession.shared.setForeground(false)
                    aprsActivity.refresh()
                }
                if phase == .inactive {
                    RadtelAPRSManager.shared.cancelReviews()
                    BBLinkAPRSSession.shared.navigation.stop("iPhone is inactive; movement beaconing and location tracking stopped.")
                    BBLinkAPRSSession.shared.cancelReview(); BBLinkAPRSSession.shared.packetSetup.cancelPreview()
                }
            }
    }
}
