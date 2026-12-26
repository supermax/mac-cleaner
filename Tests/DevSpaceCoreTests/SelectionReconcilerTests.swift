import Testing
@testable import DevSpaceCore

private func item(_ id: String, selected: Bool) -> ScannedTarget {
    ScannedTarget(
        target: CleanupTarget(id: id, title: id, explanation: "", relativePath: id, category: .packages, defaultSelected: selected, safety: .regenerable),
        bytes: 1, lastModified: nil)
}

@Test func deselectDuringRescanIsKept() {
    let results = [item("a", selected: true), item("b", selected: true), item("c", selected: false)]
    #expect(SelectionReconciler.reconcile(current: ["b"], results: results, isInitialScan: false) == ["b"])
}

@Test func initialScanUsesDefaults() {
    let results = [item("a", selected: true), item("b", selected: false)]
    #expect(SelectionReconciler.reconcile(current: [], results: results, isInitialScan: true) == ["a"])
}

@Test func newItemsOnRescanAreUnselected() {
    let results = [item("a", selected: true), item("new", selected: true)]
    #expect(SelectionReconciler.reconcile(current: ["a", "gone"], results: results, isInitialScan: false) == ["a"])
}

@Test func reportOnlyItemsAreNeverSelected() {
    var report = item("downloads", selected: false)
    var target = report.target
    target.isReportOnly = true
    target.defaultSelected = true
    report = ScannedTarget(target: target, bytes: 1, lastModified: nil)
    #expect(SelectionReconciler.reconcile(current: [], results: [report], isInitialScan: true) == [])
    #expect(SelectionReconciler.reconcile(current: ["downloads"], results: [report], isInitialScan: false) == [])
}
