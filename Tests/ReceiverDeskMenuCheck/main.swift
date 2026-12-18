import SwiftUI
import AppKit

@MainActor private final class MenuProbe: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.prohibited)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            let defaults = UserDefaults.standard
            @MainActor func viewMenu() -> NSMenu {
                guard let menu = NSApp.mainMenu?.item(withTitle: "View")?.submenu else { fail("Missing View menu") }
                menu.update()
                return menu
            }
            @MainActor func click(_ title: String, in menu: NSMenu) async {
                menu.update()
                guard let item = menu.item(withTitle: title), item.isEnabled else { fail("Missing or disabled \(title)") }
                menu.performActionForItem(at: menu.index(of: item))
                try? await Task.sleep(for: .milliseconds(350))
            }
            let options = [("Apps Sidebar", StudioPreference.sidebar), ("Pinned Stations", StudioPreference.pins),
                           ("Signal Controls", StudioPreference.controls), ("Receiver Activity", StudioPreference.activity)]
            for layout in [ReceiverDeskLayout.studio, .classic] {
                guard let menu = viewMenu().item(withTitle: "Receiver Layout")?.submenu else { fail("Missing layout menu") }
                await click(layout.title, in: menu)
                check(defaults.string(forKey: ReceiverDeskLayout.preferenceKey) == layout.rawValue)
                guard layout == .studio else { continue }
                for (name, key) in options {
                    for desired in [false, true] {
                        guard let panels = viewMenu().item(withTitle: "Studio Panels")?.submenu else { fail("Missing panels") }
                        await click(name, in: panels)
                        check((defaults.object(forKey: key) as? Bool) == desired, name)
                    }
                }
            }
            print("PASS native layout menu and four reversible Studio view preferences")
            exit(0)
        }
    }
}

@main struct DeskMenuApp: App {
    @NSApplicationDelegateAdaptor(MenuProbe.self) private var delegate
    var body: some Scene {
        Window("Offscreen layout test", id: "test") { EmptyView() }
            .defaultLaunchBehavior(.suppressed)
            .commands { ReceiverDeskCommands() }
    }
}

private func fail(_ message: String) -> Never { print("FAIL", message); exit(1) }
private func check(_ condition: Bool, _ label: String = "layout") { if !condition { fail(label) } }
