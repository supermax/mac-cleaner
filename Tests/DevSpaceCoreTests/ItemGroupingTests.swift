import Foundation
import Testing
@testable import DevSpaceCore

private func item(_ id: String, _ category: CleanupCategory, _ bytes: Int64, safety: CleanupSafety = .regenerable, path: String? = nil) -> ScannedTarget {
    let target = CleanupTarget(id: id, title: id, explanation: "about \(id)", relativePath: "", category: category,
                               defaultSelected: safety == .regenerable, safety: safety, absolutePath: path ?? "/u/\(id)")
    return ScannedTarget(target: target, bytes: bytes, lastModified: nil)
}

private let items = [
    item("DerivedData", .xcode, 500),
    item("Archives", .xcode, 300, safety: .reviewRequired),
    item("npm", .packages, 900),
    item("Unity Cache", .unity, 100),
]

@Test func groupsByCategoryLargestFirst() {
    let groups = ItemGrouping.groups(items, by: .category)
    #expect(groups.map(\.title) == ["Package caches", "Xcode", "Unity"])
    #expect(groups[1].items.map(\.id) == ["DerivedData", "Archives"])
    #expect(groups[1].bytes == 800)
    #expect(groups[1].icon == CleanupCategory.xcode.icon)
}

@Test func groupsBySafetyRegenerableFirst() {
    let groups = ItemGrouping.groups(items, by: .safety)
    #expect(groups.map(\.title) == ["Regenerable cache", "Review required"])
    #expect(groups[1].items.map(\.id) == ["Archives"])
}

@Test func noGroupingIsOneGroupLargestFirst() {
    let groups = ItemGrouping.groups(items, by: .none)
    #expect(groups.count == 1)
    #expect(groups[0].items.map(\.id) == ["npm", "DerivedData", "Archives", "Unity Cache"])
}

@Test func textFilterMatchesTitleAndPathIgnoringCase() {
    var filter = ItemFilter()
    filter.text = "deriv"
    #expect(ItemGrouping.groups(items, by: .none, filter: filter).first?.items.map(\.id) == ["DerivedData"])
    filter.text = "/U/NPM"
    #expect(ItemGrouping.groups(items, by: .none, filter: filter).first?.items.map(\.id) == ["npm"])
}

@Test func safetyFilterKeepsOnlyThatSafety() {
    var filter = ItemFilter()
    filter.safety = .reviewRequired
    let groups = ItemGrouping.groups(items, by: .category, filter: filter)
    #expect(groups.map(\.title) == ["Xcode"])
    #expect(groups[0].items.map(\.id) == ["Archives"])
}

@Test func selectedOnlyFilter() {
    var filter = ItemFilter()
    filter.selectedOnly = true
    let groups = ItemGrouping.groups(items, by: .none, filter: filter, selection: ["npm", "Unity Cache"])
    #expect(groups.first?.items.map(\.id) == ["npm", "Unity Cache"])
}

@Test func emptyGroupsAreDropped() {
    var filter = ItemFilter()
    filter.text = "nothing matches"
    #expect(ItemGrouping.groups(items, by: .category, filter: filter).isEmpty)
}

@Test func groupTotalCountsNestedItemsOnce() {
    let outer = item("Library", .xcode, 1_000, path: "/u/Library")
    let inner = item("Caches", .xcode, 400, path: "/u/Library/Caches")
    #expect(ItemGrouping.groups([outer, inner], by: .category).first?.bytes == 1_000)
}
