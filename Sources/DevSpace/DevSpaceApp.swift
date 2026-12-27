import SwiftUI
import UserNotifications
import DevSpaceCore

@main
struct DevSpaceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("DevSpace", id: "main") {
            ContentView(model: appDelegate.model)
                .frame(minWidth: 860, minHeight: 610)
                .background(WindowOpenerRegistration(appDelegate: appDelegate))
        }
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            MenuBarView(monitor: appDelegate.monitor, openMain: { appDelegate.openMainWindow() })
        } label: {
            MenuBarLabel(monitor: appDelegate.monitor, appDelegate: appDelegate)
        }

        Settings {
            SettingsView(monitor: appDelegate.monitor)
        }
    }
}

/// Hands SwiftUI's openWindow action to the app delegate, so a notification tap can reopen a closed window.
private struct WindowOpenerRegistration: View {
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Color.clear.onAppear { appDelegate.showMainWindow = { openWindow(id: "main") } }
    }
}

private struct MenuBarLabel: View {
    @ObservedObject var monitor: StorageMonitor
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: MenuBarIcon.image(for: monitor.pressure?.level))
            .onAppear { appDelegate.showMainWindow = { openWindow(id: "main") } }
    }
}

/// Owns the long-lived model and monitor, so monitoring starts at launch whether or not any view is drawn.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let model = CleanerViewModel()
    let monitor = StorageMonitor()
    var showMainWindow: (() -> Void)?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Set early, so a notification tap that launched the app is delivered.
        if NotificationService.isAvailable { UNUserNotificationCenter.current().delegate = self }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        monitor.start(observing: model)
    }

    /// Closing the window keeps DevSpace running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func openMainWindow() {
        NSApp.activate()
        if let showMainWindow {
            showMainWindow()
        } else {
            NSApp.windows.first { $0.identifier?.rawValue == "main" }?.makeKeyAndOrderFront(nil)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run {
            openMainWindow()
            model.scan()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
