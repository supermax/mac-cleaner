import SwiftUI
import AppKit
import DevSpaceCore

@MainActor
final class CleanerViewModel: ObservableObject {
    @Published var items: [ScannedTarget] = []
    @Published var selection: Set<String> = []
    @Published var isScanning = false
    @Published var status = "Ready to scan your developer caches."
    @Published var showingConfirmation = false
    @Published var showingAbout = false
    @Published var showingCleanupResult = false
    @Published var cleanupResult = ""
    @Published var storagePressure: StoragePressure?
    private var hasCompletedInitialScan = false

    init() { scan() }

    var selectedBytes: Int64 { items.filter { selection.contains($0.id) }.reduce(0) { $0 + $1.bytes } }
    var foundBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
    var selectedItems: [ScannedTarget] { items.filter { selection.contains($0.id) } }
    var allItemsSelected: Bool { !items.isEmpty && selection.count == items.count }

    var openRelevantApps: [String] {
        let selectedCategories = Set(selectedItems.map(\.target.category))
        let knownApps: [(CleanupCategory, String, [String])] = [
            (.xcode, "Xcode", ["xcode"]),
            (.simulators, "Simulator", ["simulator"]),
            (.unity, "Unity", ["unity"]),
            (.android, "Android Studio", ["android studio", "androidstudio"]),
            (.browsers, "Google Chrome", ["google chrome", "chrome"]),
            (.browsers, "Safari", ["safari"]),
            (.ide, "VS Code", ["visual studio code", "vscode"]),
            (.ide, "JetBrains IDE", ["jetbrains", "intellij", "rider", "pycharm", "webstorm", "clion"]),
            (.aiAgents, "Codex", ["com.openai.codex", "codex"]),
            (.aiAgents, "ChatGPT", ["chatgpt", "com.openai.chat"]),
            (.aiAgents, "Claude", ["claude", "anthropic"]),
            (.aiAgents, "Orca", ["orca", "stablyai"]),
            (.aiAgents, "Cursor", ["cursor"]),
            (.containers, "Docker Desktop", ["docker"]),
            (.virtualMachines, "Parallels Desktop", ["parallels"]),
            (.virtualMachines, "VirtualBox", ["virtualbox"]),
            (.virtualMachines, "VMware Fusion", ["vmware"])
        ]
        let runningNames = NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            let name = (app.localizedName ?? "") + " " + (app.bundleIdentifier ?? "")
            return name.lowercased()
        }
        return knownApps.compactMap { category, displayName, hints in
            guard selectedCategories.contains(category) else { return nil }
            return runningNames.contains { runningName in hints.contains { runningName.contains($0) } } ? displayName : nil
        }
        .removingDuplicates()
        .sorted()
    }

    func toggleAll() {
        if allItemsSelected { selection.removeAll() }
        else { selection = Set(items.map(\.id)) }
    }

    func scan() {
        let previousSelection = selection
        let shouldPreserveSelection = hasCompletedInitialScan
        isScanning = true
        status = "Scanning local developer caches…"
        Task.detached(priority: .userInitiated) {
            let targets = CleanupTarget.defaults + CleanupTarget.temporaryBuildArtifacts()
            let results = targets.compactMap { target -> ScannedTarget? in
                let measurement = DiskScanner.measure(of: target.url)
                return measurement.bytes > 0 ? ScannedTarget(target: target, bytes: measurement.bytes, lastModified: measurement.lastModified) : nil
            }.sorted { $0.bytes > $1.bytes }
            let pressure = DiskScanner.storagePressure()
            await MainActor.run {
                self.items = results
                let availableIDs = Set(results.map(\.id))
                self.selection = shouldPreserveSelection
                    ? previousSelection.intersection(availableIDs)
                    : Set(results.filter { $0.target.defaultSelected }.map(\.id))
                self.storagePressure = pressure
                self.hasCompletedInitialScan = true
                self.isScanning = false
                self.status = results.isEmpty ? "No known cleanup locations contain files." : "Found \(Self.formatter.string(fromByteCount: self.foundBytes)). Review the selections before cleaning."
            }
        }
    }

    func clean() {
        let selected = selectedItems
        let urls = selected.map { $0.target.url }
        let selectedBytes = selected.reduce(0) { $0 + $1.bytes }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.recycle(urls) { recycledURLs, error in
            DispatchQueue.main.async {
                let reportedPaths = recycledURLs.keys.map(\.path)
                let movedPaths = Set(reportedPaths.isEmpty && error == nil ? urls.map(\.path) : reportedPaths)
                let movedItems = selected.filter { movedPaths.contains($0.target.url.path) }
                let movedBytes = movedItems.reduce(0) { $0 + $1.bytes }
                let movedCount = movedItems.count
                if movedCount == urls.count {
                    let message = "Moved \(Self.formatter.string(fromByteCount: selectedBytes)) across \(movedCount) item\(movedCount == 1 ? "" : "s") to the Trash. Empty Trash to reclaim the disk space."
                    self.status = message
                    self.cleanupResult = message
                } else {
                    let errorDetail = error.map { " \($0.localizedDescription)" } ?? ""
                    let message = "Moved \(movedCount) of \(urls.count) selected items (\(Self.formatter.string(fromByteCount: movedBytes))). \(urls.count - movedCount) item\(urls.count - movedCount == 1 ? "" : "s") remained in place.\(errorDetail)"
                    self.status = message
                    self.cleanupResult = message
                }
                self.showingCleanupResult = true
                self.showingConfirmation = false
                self.scan()
            }
        }
    }

    static let formatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter(); formatter.allowedUnits = [.useGB, .useMB, .useKB]; formatter.countStyle = .file
        return formatter
    }()
}

struct ContentView: View {
    @StateObject private var model = CleanerViewModel()

    var body: some View {
        VStack(spacing: 0) {
            header
            if let pressure = model.storagePressure {
                storagePressureBanner(pressure)
                Divider()
            }
            Divider()
            if model.isScanning && model.items.isEmpty {
                Spacer(); ProgressView("Measuring folders…").controlSize(.large); Spacer()
            } else if model.items.isEmpty {
                ContentUnavailableView("Nothing to clean here", systemImage: "checkmark.circle", description: Text("The developer cache locations DevSpace checks are empty."))
            } else {
                List {
                    ForEach(model.items) { item in
                        CleanupRow(
                            item: item,
                            isSelected: Binding(
                                get: { model.selection.contains(item.id) },
                                set: { selected in
                                    if selected { model.selection.insert(item.id) }
                                    else { model.selection.remove(item.id) }
                                }
                            )
                        )
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
            Divider()
            footer
        }
        .alert(confirmationTitle, isPresented: $model.showingConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button(model.openRelevantApps.isEmpty ? "Move to Trash" : "Move Anyway", role: .destructive) { model.clean() }
        } message: {
            Text(confirmationMessage)
        }
        .alert("About DevSpace", isPresented: $model.showingAbout) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("DevSpace only scans the listed locations in your home folder. It never runs with administrator privileges and moves selected folders to the Trash rather than deleting them permanently.")
        }
        .alert("Cleanup result", isPresented: $model.showingCleanupResult) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.cleanupResult)
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            Image(systemName: "internaldrive.fill").font(.system(size: 28)).foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 3) {
                Text("DevSpace").font(.title2.weight(.bold))
                Text("A safe cleanup pass for game-development machines").foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.showingAbout = true } label: { Image(systemName: "info.circle") }.buttonStyle(.plain).help("How DevSpace works")
            Button { model.toggleAll() } label: {
                Label(model.allItemsSelected ? "Deselect all" : "Select all", systemImage: model.allItemsSelected ? "square" : "checkmark.square")
            }
            .disabled(model.items.isEmpty || model.isScanning)
            Button { model.scan() } label: { Label("Scan again", systemImage: "arrow.clockwise") }
                .disabled(model.isScanning)
        }
        .padding(22)
    }

    private var footer: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.status).foregroundStyle(.secondary).lineLimit(2)
                if !model.isScanning { Text("Selected: \(CleanerViewModel.formatter.string(fromByteCount: model.selectedBytes))").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Button("Move Selected to Trash", systemImage: "trash") { model.showingConfirmation = true }
                .buttonStyle(.borderedProminent)
                .disabled(model.selection.isEmpty || model.isScanning)
        }
        .padding(18)
    }

    private func storagePressureBanner(_ pressure: StoragePressure) -> some View {
        let available = CleanerViewModel.formatter.string(fromByteCount: pressure.availableBytes)
        let total = CleanerViewModel.formatter.string(fromByteCount: pressure.totalBytes)
        let (icon, title, detail, tint): (String, String, String, Color) = switch pressure.level {
        case .normal: ("internaldrive", "Storage looks healthy", "\(available) available of \(total).", .green)
        case .warning: ("exclamationmark.triangle.fill", "Storage is getting tight", "\(available) available of \(total). Review larger caches before your next build.", .orange)
        case .urgent: ("exclamationmark.octagon.fill", "Low storage — clean up before building", "Only \(available) available of \(total). Clear selected caches and empty Trash before a large Unity/Xcode build.", .red)
        }
        return HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .background(tint.opacity(0.08))
    }

    private var confirmationMessage: String {
        let size = CleanerViewModel.formatter.string(fromByteCount: model.selectedBytes)
        let openApps = model.openRelevantApps
        if openApps.isEmpty {
            return "\(size) will be moved to the Trash. This is reversible until you empty the Trash. Quit Xcode, Unity, Android Studio, Docker Desktop, browsers, and IDEs before cleaning any of their caches."
        }
        return "\(size) will be moved to the Trash. This is reversible until you empty the Trash. Quit these open related apps first: \(openApps.joined(separator: ", "))."
    }

    private var confirmationTitle: String {
        model.openRelevantApps.isEmpty ? "Move selected files to Trash?" : "Quit running apps before cleanup"
    }
}

private extension Array where Element: Hashable {
    func removingDuplicates() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

private struct CleanupRow: View {
    let item: ScannedTarget
    @Binding var isSelected: Bool
    var body: some View {
        HStack(spacing: 14) {
            Toggle("", isOn: $isSelected)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .help(isSelected ? "Remove from cleanup selection" : "Add to cleanup selection")
            Image(systemName: item.target.category.icon).font(.title3).foregroundStyle(color(for: item.target.category)).frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.target.title).fontWeight(.semibold)
                Text(item.target.explanation).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                HStack(spacing: 6) {
                    Text(item.target.safety.label)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(item.target.safety == .regenerable ? Color.green.opacity(0.15) : Color.orange.opacity(0.16), in: Capsule())
                        .foregroundStyle(item.target.safety == .regenerable ? .green : .orange)
                    Text(item.target.url.path).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(1)
                }
                if let lastModified = item.lastModified {
                    Text("Modified \(lastModified.formatted(.relative(presentation: .named)))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Text(CleanerViewModel.formatter.string(fromByteCount: item.bytes)).font(.headline.monospacedDigit())
        }
        .padding(.vertical, 6)
    }
    private func color(for category: CleanupCategory) -> Color {
        switch category {
        case .xcode: .blue
        case .simulators: .purple
        case .unity: .orange
        case .android: .green
        case .containers: .teal
        case .ide: .pink
        case .aiAgents: .indigo
        case .packages: .yellow
        case .languages: .mint
        case .virtualMachines: .red
        case .browsers: .cyan
        case .downloads: .indigo
        }
    }
}
