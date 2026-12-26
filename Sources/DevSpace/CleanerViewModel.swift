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
    @Published var trashSize: TrashSize?
    private var hasCompletedInitialScan = false
    /// Increases with each scan, so an older scan finishing late can't overwrite a newer one.
    private var scanGeneration = 0

    init() { scan() }

    /// Items that can be ticked and moved to Trash. Report-only items (Downloads) are shown but never moved.
    var selectableItems: [ScannedTarget] { items.filter { !$0.target.isReportOnly } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.bytes } }
    var foundBytes: Int64 { selectableItems.reduce(0) { $0 + $1.bytes } }
    var selectedItems: [ScannedTarget] { selectableItems.filter { selection.contains($0.id) } }
    var allItemsSelected: Bool { !selectableItems.isEmpty && selection.count == selectableItems.count }

    /// Running related apps and open projects for the current selection, evaluated when asked
    /// (the confirmation dialog asks each time it opens), not when the scan ran.
    var openRelevantApps: [String] {
        let running = NSWorkspace.shared.runningApplications.compactMap { app -> RunningApp? in
            guard let bundleID = app.bundleIdentifier else { return nil }
            return RunningApp(bundleID: bundleID, name: app.localizedName)
        }
        return RunningAppMatcher.warnings(for: selectedItems.map(\.target), running: running)
    }

    func toggleAll() {
        if allItemsSelected { selection.removeAll() }
        else { selection = Set(selectableItems.map(\.id)) }
    }

    func scan() {
        scanGeneration += 1
        let generation = scanGeneration
        isScanning = true
        status = "Scanning local developer caches…"
        let service = ScanService()
        Task.detached(priority: .userInitiated) {
            let scan = await service.run()
            let results = scan.items
            let pressure = scan.pressure
            let trash = DiskScanner.trashSize()
            await MainActor.run {
                guard generation == self.scanGeneration else { return }
                self.items = results
                // Read the selection now, at completion, so changes made during the scan are kept.
                self.selection = SelectionReconciler.reconcile(current: self.selection, results: results, isInitialScan: !self.hasCompletedInitialScan)
                self.storagePressure = pressure
                self.trashSize = trash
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

    var trashDescription: String {
        switch trashSize {
        case .bytes(let bytes): "Trash holds \(Self.formatter.string(fromByteCount: bytes)) — space returns only after you empty it."
        case .unreadable: "Trash size unavailable."
        case nil: ""
        }
    }

    /// Shows the item in Finder. Never changes the selection, reads contents, or downloads cloud files.
    func reveal(_ item: ScannedTarget) {
        switch FinderReveal.resolve(item.target.url) {
        case .select(let url):
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .openParent(let parent):
            NSWorkspace.shared.open(parent)
            status = "\(item.target.title) no longer exists. Showing its folder — scan again to refresh the list."
        case .missing:
            status = "\(item.target.title) no longer exists. Scan again to refresh the list."
        }
    }

    func copyPath(_ item: ScannedTarget) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.target.url.path, forType: .string)
    }

    func openTrash() {
        NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash"))
    }

    static let formatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter(); formatter.allowedUnits = [.useGB, .useMB, .useKB]; formatter.countStyle = .file
        return formatter
    }()
}
