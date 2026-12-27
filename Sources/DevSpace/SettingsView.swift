import SwiftUI
import DevSpaceCore

struct SettingsView: View {
    @ObservedObject var monitor: StorageMonitor
    private let GB: Int64 = 1_000_000_000

    var body: some View {
        Form {
            Section("Alerts") {
                // Bounded against each other, so a click can never produce urgent ≥ warning.
                Stepper(value: gigabytes(\.thresholds.warningBytes), in: max(5, gigabytes(\.thresholds.urgentBytes).wrappedValue + 1)...400, step: 5) {
                    Text("Warn below \(gigabytes(\.thresholds.warningBytes).wrappedValue) GB free")
                }
                Stepper(value: gigabytes(\.thresholds.urgentBytes), in: 1...max(1, gigabytes(\.thresholds.warningBytes).wrappedValue - 1), step: 1) {
                    Text("Urgent below \(gigabytes(\.thresholds.urgentBytes).wrappedValue) GB free")
                }
                Stepper(value: gigabytes(\.thresholds.recoveryMarginBytes), in: 1...50, step: 1) {
                    Text("Recovery margin \(gigabytes(\.thresholds.recoveryMarginBytes).wrappedValue) GB")
                }
                .help("Free space must rise this far above a threshold before DevSpace treats it as recovered.")
                Stepper(value: $monitor.settings.checkIntervalMinutes, in: MonitorSettings.intervalRange, step: 5) {
                    Text("Check free space every \(monitor.settings.checkIntervalMinutes) minutes")
                }
                Toggle("Run a full scan once a day", isOn: $monitor.settings.dailyFullScan)
                Text("Scheduled checks only scan and notify. They never move anything to Trash.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Notifications") {
                Toggle("Send low-storage notifications", isOn: $monitor.settings.notificationsEnabled)
                    .disabled(!monitor.isBundled)
                if !monitor.isBundled {
                    Text("Notifications and login item are available in the installed app.")
                        .foregroundStyle(.secondary)
                } else if monitor.settings.notificationsEnabled {
                    if let problem = monitor.notificationProblem {
                        Text(problem).foregroundStyle(.orange)
                    } else {
                        Text("macOS allows DevSpace to send notifications.").foregroundStyle(.secondary)
                    }
                    Button("Open Notification Settings…") { monitor.openNotificationSettings() }
                } else {
                    Text("DevSpace still checks free space and shows it in the menu bar, but won't send alerts.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Project folders") {
                if monitor.settings.projectRoots.isEmpty {
                    Text("Using: " + (ProjectArtifactScanner.defaultRoots().map { $0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }.joined(separator: ", ").nonEmpty ?? "none found (~/Git, ~/Projects, ~/Developer, ~/Documents/GitHub)"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(monitor.settings.projectRoots, id: \.self) { path in
                    HStack {
                        Text(path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Remove", systemImage: "minus.circle") { monitor.settings.projectRoots.removeAll { $0 == path } }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                Button("Add Folder…") { monitor.addProjectRoot() }
                if let error = monitor.projectRootError {
                    Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                Text("DevSpace looks for build output (Unity Library, node_modules, .build…) in these folders. Folders on external disks are skipped.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Startup") {
                Toggle("Launch at login", isOn: $monitor.settings.launchAtLogin)
                    .disabled(!monitor.isBundled)
                if let error = monitor.loginItemError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { monitor.refreshAuthorization() }
        .frame(width: 500, height: 680)
        .padding(.vertical, 8)
    }

    /// Binds a byte threshold to whole gigabytes.
    private func gigabytes(_ keyPath: WritableKeyPath<MonitorSettings, Int64>) -> Binding<Int> {
        Binding(
            get: { Int(monitor.settings[keyPath: keyPath] / GB) },
            set: { monitor.settings[keyPath: keyPath] = Int64($0) * GB })
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
