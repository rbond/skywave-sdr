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
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              response.notification.request.content.categoryIdentifier == SatellitePassReminder.category else { return }
        await SatellitePassAlerts.shared.openNotification(savedPassID: response.notification.request.content.userInfo["savedPassID"] as? String)
    }
}

@main
struct SkywaveRemoteApp: App {
    @UIApplicationDelegateAdaptor(SkywaveRemoteAppDelegate.self) private var appDelegate
    @StateObject private var client = RemoteClient()
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            RemoteRootView(client: client)
                .task { client.activate(startDiscovery: false) }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        client.activate(startDiscovery: false); SatellitePassAlerts.shared.refresh()
                        SatelliteWidgetPublisher.shared.refresh()
                    }
                    if phase == .background { client.suspend() }
                }
        }
    }
}
