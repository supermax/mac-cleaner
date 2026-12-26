import Foundation

/// Decides which items are ticked after a scan finishes.
public enum SelectionReconciler {
    /// - On the initial scan, returns the ids of items that are selected by default.
    /// - On a rescan, keeps only the user's current choices that still exist, so items
    ///   the user unticked stay unticked and newly found items arrive unselected.
    ///
    /// Callers must pass the selection as it is when the scan *completes*, not a copy
    /// captured when the scan started.
    /// Report-only items are never selected.
    public static func reconcile(current: Set<String>, results: [ScannedTarget], isInitialScan: Bool) -> Set<String> {
        let selectable = results.filter { !$0.target.isReportOnly }
        if isInitialScan {
            return Set(selectable.filter { $0.target.defaultSelected }.map(\.id))
        }
        return current.intersection(selectable.map(\.id))
    }
}
