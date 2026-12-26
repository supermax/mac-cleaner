import Testing
@testable import DevSpaceCore

private func item(_ id: String, selected: Bool) -> ScannedTarget {
    ScannedTarget(
        target: CleanupTarget(id: id, title: id, explanation: "", relativePath: id, category: .packages, defaultSelected: selected, safety: .regenerable),
        bytes: 1, lastModified: nil)
}

@Test func deselectDuringRescanIsKept() {
    let results = [item("a", selected: true), item("b", selected: true), item("c", selected: false)]
    #expect(SelectionReconciler.reconcile(userChoices: ["a": false], results: results) == ["b"])
}

@Test func initialScanUsesDefaults() {
    let results = [item("a", selected: true), item("b", selected: false)]
    #expect(SelectionReconciler.reconcile(userChoices: [:], results: results) == ["a"])
}

@Test func userTickedItemStaysTicked() {
    let results = [item("a", selected: false)]
    #expect(SelectionReconciler.reconcile(userChoices: ["a": true], results: results) == ["a"])
}

// PR #2: an automatic tick follows the refreshed default (a project that became active is unticked).
@Test func automaticSelectionFollowsNewDefault() {
    let results = [item("a", selected: false)]
    #expect(SelectionReconciler.reconcile(userChoices: [:], results: results) == [])
}

@Test func reportOnlyItemsAreNeverSelected() {
    var report = item("downloads", selected: false)
    var target = report.target
    target.isReportOnly = true
    target.defaultSelected = true
    report = ScannedTarget(target: target, bytes: 1, lastModified: nil)
    #expect(SelectionReconciler.reconcile(userChoices: [:], results: [report]) == [])
    #expect(SelectionReconciler.reconcile(userChoices: ["downloads": true], results: [report]) == [])
}
