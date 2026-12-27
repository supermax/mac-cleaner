import SwiftUI
import AppKit
import DevSpaceCore

@MainActor
final class CleanerViewModel: ObservableObject {
    @Published var items: [ScannedTarget] = [] { didSet { updateIncludedIn() } }
    @Published var selection: Set<String> = [] {
        didSet {
            // Every tick or untick by the user is remembered, so a rescan keeps it; a scan's own update isn't.
            if !applyingScan {
                for id in selection.subtracting(oldValue) { userChoices[id] = true }
                for id in oldValue.subtracting(selection) { userChoices[id] = false }
            }
            updateIncludedIn()
        }
    }
    /// The user's explicit choices by item id. Items without one follow their default after each scan.
    private var userChoices: [String: Bool] = [:]
    private var applyingScan = false
    @Published var isScanning = false
    @Published var status = "Ready to scan your developer caches."
    @Published var showingConfirmation = false
    @Published var showingAbout = false
    @Published var showingCleanupResult = false
    @Published var cleanupResult = ""
    @Published var storagePressure: StoragePressure?
    @Published var trashSize: TrashSize?
    /// Report-only findings (simulator runtimes, a large Trash). DevSpace never runs their commands.
    @Published var insights: [Insight] = []
    /// Increases with each scan, so an older scan finishing late can't overwrite a newer one.
    private var scanGeneration = 0

    init() { scan() }

    /// Items that can be ticked and moved to Trash. Report-only items (Downloads) are shown but never moved.
    var selectableItems: [ScannedTarget] { items.filter { !$0.target.isReportOnly } }
    var selectedBytes: Int64 { TargetSet.totalBytes(TargetSet.effective(selectedItems)) }
    var foundBytes: Int64 { TargetSet.totalBytes(selectableItems) }
    var foundIsApproximate: Bool { TargetSet.totalIsApproximate(selectableItems) }
    var selectedIsApproximate: Bool { TargetSet.totalIsApproximate(TargetSet.effective(selectedItems)) }
    static let approximateHelp = "May be over-counted: too many hard-linked files to check."
    var selectedItems: [ScannedTarget] { selectableItems.filter { selection.contains($0.id) } }
    /// How the list is grouped. Category by default; remembered between launches.
    @Published var groupBy: GroupBy = GroupBy(rawValue: UserDefaults.standard.string(forKey: "groupBy") ?? "") ?? .category {
        didSet { UserDefaults.standard.set(groupBy.rawValue, forKey: "groupBy") }
    }
    @Published var filter = ItemFilter()
    /// Groups the user has collapsed, by group id.
    @Published var collapsedGroups: Set<String> = []

    var groups: [ItemGroup] { ItemGrouping.groups(items, by: groupBy, filter: filter, selection: selection) }
    /// Items shown under the current filter that can be ticked.
    var visibleSelectableItems: [ScannedTarget] { groups.flatMap(\.items).filter { !$0.target.isReportOnly } }
    var visibleCount: Int { groups.reduce(0) { $0 + $1.items.count } }

    /// Select all / Deselect all act on the items shown, so a filter narrows them.
    var allItemsSelected: Bool {
        let visible = visibleSelectableItems
        return !visible.isEmpty && visible.allSatisfy { selection.contains($0.id) }
    }

    func isGroupSelected(_ group: ItemGroup) -> Bool {
        let selectable = group.items.filter { !$0.target.isReportOnly }
        return !selectable.isEmpty && selectable.allSatisfy { selection.contains($0.id) }
    }

    func toggleGroup(_ group: ItemGroup) {
        let ids = group.items.filter { !$0.target.isReportOnly }.map(\.id)
        if isGroupSelected(group) { selection.subtract(ids) } else { selection.formUnion(ids) }
    }

    /// The selected item that already includes each row, by row id (its row shows "Included in …").
    /// Worked out once per change of items or selection, not once per row per redraw.
    private(set) var includedIn: [String: ScannedTarget] = [:]

    private func updateIncludedIn() {
        let selected = selectedItems
        var map: [String: ScannedTarget] = [:]
        for item in items {
            if let outer = TargetSet.selectedAncestor(of: item, selected: selected) { map[item.id] = outer }
        }
        includedIn = map
    }

    func includingItem(for item: ScannedTarget) -> ScannedTarget? { includedIn[item.id] }

    /// What the open confirmation shows and what Move then moves; ticking more items later doesn't change it.
    @Published var plan = CleanupPlan()
    /// True while the confirmation is being prepared; the Move button is disabled meanwhile.
    @Published var isPreparingCleanup = false

    func prepareConfirmation() {
        guard !isPreparingCleanup else { return }
        isPreparingCleanup = true
        let selected = selectedItems
        let all = items
        let selectionAtStart = selection
        let generationAtStart = scanGeneration
        let running = NSWorkspace.shared.runningApplications.compactMap { app -> RunningApp? in
            guard let bundleID = app.bundleIdentifier else { return nil }
            return RunningApp(bundleID: bundleID, name: app.localizedName)
        }
        Task.detached(priority: .userInitiated) {
            let plan = CleanupPlan.make(selected: selected, all: all, running: running)
            await MainActor.run {
                self.isPreparingCleanup = false
                // The confirmation must show what is ticked now: if the ticks or the list changed while it was
                // being prepared, it's stale. Don't show it; the user clicks again.
                guard self.selection == selectionAtStart, self.scanGeneration == generationAtStart else {
                    self.status = "The selection changed while the confirmation was being prepared. Click Move to Trash again."
                    return
                }
                self.plan = plan
                self.showingConfirmation = true
            }
        }
    }

    func toggleAll() {
        let ids = visibleSelectableItems.map(\.id)
        if allItemsSelected { selection.subtract(ids) } else { selection.formUnion(ids) }
    }

    func scan() {
        scanGeneration += 1
        let generation = scanGeneration
        isScanning = true
        status = "Scanning developer caches and project folders…"
        let service = ScanService.standard(settings: MonitorSettings.load(from: .standard), runningBundleIDs: RunningApps.bundleIDs())
        Task.detached(priority: .userInitiated) {
            let scan = await service.run()
            let results = scan.items
            let insights = scan.insights
            let pressure = scan.pressure
            let trash = scan.trash // measured once by the scan, shared with the Trash insight
            await MainActor.run {
                guard generation == self.scanGeneration else { return }
                self.items = results
                // Read the selection now, at completion, so changes made during the scan are kept.
                self.applyingScan = true
                self.selection = SelectionReconciler.reconcile(userChoices: self.userChoices, results: results)
                self.applyingScan = false
                self.storagePressure = pressure
                self.trashSize = trash
                self.insights = insights
                self.isScanning = false
                self.status = results.isEmpty ? "No known cleanup locations contain files." : "Found \(self.foundIsApproximate ? "about " : "")\(Self.formatter.string(fromByteCount: self.foundBytes)). Review the selections before cleaning."
            }
        }
    }

    func clean() {
        // Move exactly what the confirmation showed: its outermost items (anything inside them goes along).
        let selected = plan.items
        let urls = selected.map { $0.target.url }
        let selectedBytes = plan.bytes
        // Everything listed now, so items inside a moved folder can be found after the move.
        let listedBefore = items
        plan = CleanupPlan()
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.recycle(urls) { recycledURLs, error in
            DispatchQueue.main.async {
                let reportedPaths = recycledURLs.keys.map(\.path)
                let movedPaths = Set(reportedPaths.isEmpty && error == nil ? urls.map(\.path) : reportedPaths)
                let movedItems = selected.filter { movedPaths.contains($0.target.url.path) }
                // A moved item that comes back later (a cache rebuilt) starts from its default again, and so does
                // every listed item inside it, which moved along.
                for id in SelectionReconciler.choicesToReset(moved: movedItems, listed: listedBefore) { self.userChoices[id] = nil }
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

    func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        status = "Copied: \(text)"
    }

    /// Opens the Trash in Finder. macOS protects ~/.Trash, so opening the folder from DevSpace silently does
    /// nothing; asking Finder to open its Trash works (macOS asks once to let DevSpace control Finder).
    func openTrash() {
        // NSAppleScript belongs on the main thread.
        var error: NSDictionary?
        NSAppleScript(source: "tell application \"Finder\"\nactivate\nopen trash\nend tell")?.executeAndReturnError(&error)
        guard error != nil else { return }
        // Not allowed to control Finder: hand the folder to Finder directly instead.
        if let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") {
            NSWorkspace.shared.open([FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash")],
                                    withApplicationAt: finder, configuration: NSWorkspace.OpenConfiguration())
        }
        status = "To open the Trash from DevSpace, allow it to control Finder in System Settings › Privacy & Security › Automation. Or click the Trash in the Dock."
    }

    static let formatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter(); formatter.allowedUnits = [.useGB, .useMB, .useKB]; formatter.countStyle = .file
        return formatter
    }()
}

enum RunningApps {
    /// Bundle ids of apps running now. Safe to call from any thread.
    static func bundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }
}
