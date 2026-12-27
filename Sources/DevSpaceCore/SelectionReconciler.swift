import Foundation

/// Decides which items are ticked after a scan finishes.
public enum SelectionReconciler {
    /// An item the user ticked or unticked keeps that choice. Every other item follows its refreshed
    /// default, so an automatic tick is cleared when the item is no longer eligible (it became incomplete,
    /// review-required, or was changed recently). Report-only items are never selected.
    ///
    /// Callers pass the choices as they are when the scan *completes*, so changes made during the scan count.
    public static func reconcile(userChoices: [String: Bool], results: [ScannedTarget]) -> Set<String> {
        Set(results
            .filter { !$0.target.isReportOnly && (userChoices[$0.id] ?? $0.target.defaultSelected) }
            .map(\.id))
    }

    /// The ids whose remembered choice is cleared after a move to Trash: each moved item and every listed item
    /// inside one (it moved along). If any comes back later (a cache rebuilt), it starts from its default.
    /// `listed` is the list as it was before the move.
    public static func choicesToReset(moved: [ScannedTarget], listed: [ScannedTarget]) -> Set<String> {
        Set(moved.map(\.id)).union(listed.filter { TargetSet.selectedAncestor(of: $0, selected: moved) != nil }.map(\.id))
    }
}
