import SwiftUI

@main
struct SkywaveRemoteApp: App {
    @StateObject private var client = RemoteClient()
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            RemoteRootView(client: client)
                .task { client.activate() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { client.activate() }
                    if phase == .background { client.suspend() }
                }
        }
    }
}
