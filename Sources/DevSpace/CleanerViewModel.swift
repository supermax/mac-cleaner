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
        isScanning = true
        status = "Scanning local developer caches…"
        Task.detached(priority: .userInitiated) {
            let targets = CleanupTarget.defaults + CleanupTarget.temporaryBuildArtifacts()
            let results = targets.compactMap { target -> ScannedTarget? in
                let measurement = DiskScanner.measure(of: target.url)
                return measurement.bytes > 0 ? ScannedTarget(target: target, bytes: measurement.bytes, lastModified: measurement.lastModified, isComplete: measurement.isComplete) : nil
            }.sorted { $0.bytes > $1.bytes }
            let pressure = DiskScanner.storagePressure()
            await MainActor.run {
                self.items = results
                // Read the selection now, at completion, so changes made during the scan are kept.
                self.selection = SelectionReconciler.reconcile(current: self.selection, results: results, isInitialScan: !self.hasCompletedInitialScan)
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

extension Array where Element: Hashable {
    func removingDuplicates() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
