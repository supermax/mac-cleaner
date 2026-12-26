import SwiftUI
import DevSpaceCore

struct MenuBarView: View {
    @ObservedObject var monitor: StorageMonitor
    let openMain: () -> Void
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
            Text(monitor.isBundled
                 ? "Notifications are off — turn them on in System Settings › Notifications › DevSpace"
                 : problem)
            if monitor.isBundled {
                Button("Open Notification Settings…") { monitor.openNotificationSettings() }
            }
        }
        Divider()
        Button("Check now") { monitor.checkNow() }
        Button("Open DevSpace") { openMain() }
        SettingsLink { Text("Settings…") }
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
