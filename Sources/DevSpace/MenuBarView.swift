import SwiftUI
import DevSpaceCore

struct MenuBarView: View {
    @ObservedObject var monitor: StorageMonitor
    let openMain: () -> Void
    @Environment(\.openSettings) private var openSettings
    private let formatter = CleanerViewModel.formatter

    var body: some View {
        if let pressure = monitor.pressure {
            Text("\(formatter.string(fromByteCount: pressure.availableBytes)) free of \(formatter.string(fromByteCount: pressure.totalBytes))")
            Text(Self.levelText(pressure.level))
        } else {
            Text("Free space unknown")
        }
        if let lastCheck = monitor.lastCheck {
            Text("Last check \(lastCheck.formatted(date: .omitted, time: .shortened))")
        }
        switch monitor.trashSize {
        case .bytes(let bytes): Text("Trash holds \(formatter.string(fromByteCount: bytes))")
        case .unreadable: Text("Trash size unavailable")
        case nil: EmptyView()
        }
        if let problem = monitor.notificationProblem {
            Divider()
            Text(problem)
            if monitor.isBundled {
                Button("Open Notification Settings…") { monitor.openNotificationSettings() }
            }
        } else if !monitor.settings.notificationsEnabled {
            Divider()
            Text("Low-storage notifications are turned off in Settings")
        }
        Divider()
        Button("Check now") { monitor.checkNow() }
            .onAppear { monitor.refreshAuthorization() }
        Button("Open DevSpace") { openMain() }
        Button("Settings…") {
            // A menu bar menu doesn't activate the app, so the Settings window would open behind
            // other apps (or not at all). Activate first, then bring the window forward.
            NSApp.activate()
            openSettings()
            DispatchQueue.main.async {
                NSApp.windows.first { $0.identifier?.rawValue.contains("Settings") == true }?.makeKeyAndOrderFront(nil)
            }
        }
        .keyboardShortcut(",")
        Divider()
        Button("Quit DevSpace") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    static func levelText(_ level: StoragePressure.Level) -> String {
        switch level {
        case .normal: "Storage looks healthy"
        case .warning: "Running short of storage"
        case .urgent: "Storage almost full"
        }
    }

    static func icon(_ level: StoragePressure.Level?) -> String {
        switch level {
        case .urgent: "exclamationmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        default: "internaldrive"
        }
    }
}
