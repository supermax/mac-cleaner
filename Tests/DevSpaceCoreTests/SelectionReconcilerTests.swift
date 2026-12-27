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

// PR #2 round 2: items listed inside a moved folder moved with it, so their remembered choices are cleared too.
@Test func choicesResetForMovedItemsAndTheirContents() {
    let outer = item("DevSpaceTest/Caches", selected: true)
    let inner = item("DevSpaceTest/Caches/inner", selected: false)
    let other = item("DevSpaceTest/Other", selected: false)
    #expect(SelectionReconciler.choicesToReset(moved: [outer], listed: [outer, inner, other]) == [outer.id, inner.id])
}
