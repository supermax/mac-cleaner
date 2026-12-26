import SwiftUI
import UserNotifications
import DevSpaceCore

@main
struct DevSpaceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = CleanerViewModel()
    @StateObject private var monitor = StorageMonitor()

    var body: some Scene {
        Window("DevSpace", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 860, minHeight: 610)
        }
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            MenuBarView(monitor: monitor, openMain: { appDelegate.openMainWindow() })
        } label: {
            MenuBarLabel(monitor: monitor, model: model, appDelegate: appDelegate)
        }

        Settings {
            SettingsView(monitor: monitor)
        }
    }
}

/// The menu bar icon. It is always rendered, so it also wires the app delegate and the monitor.
private struct MenuBarLabel: View {
    @ObservedObject var monitor: StorageMonitor
    @ObservedObject var model: CleanerViewModel
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: MenuBarView.icon(monitor.pressure?.level))
            .onAppear {
                appDelegate.showMainWindow = { openWindow(id: "main") }
                appDelegate.model = model
                monitor.start()
            }
            .onReceive(model.$items) { items in
                if !items.isEmpty { monitor.update(from: items) }
            }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var showMainWindow: (() -> Void)?
    weak var model: CleanerViewModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard NotificationService.isAvailable else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    /// Closing the window keeps DevSpace running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func openMainWindow() {
        showMainWindow?()
        NSApp.activate()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run {
            openMainWindow()
            model?.scan()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
