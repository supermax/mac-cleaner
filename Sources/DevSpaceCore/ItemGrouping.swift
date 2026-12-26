import Foundation

public enum GroupBy: String, CaseIterable, Sendable {
    case category = "Category", safety = "Safety", none = "None"
}

public enum SafetyFilter: String, CaseIterable, Sendable {
    case all = "All", regenerable = "Regenerable", reviewRequired = "Review required"
}

public struct ItemFilter: Sendable, Equatable {
    public var text = ""
    public var safety = SafetyFilter.all
    public var selectedOnly = false
    public init() {}
    public var isActive: Bool { !text.trimmingCharacters(in: .whitespaces).isEmpty || safety != .all || selectedOnly }
}

public struct ItemGroup: Identifiable, Sendable {
    public var id: String
    public var title: String
    public var icon: String?
    public var items: [ScannedTarget]
    /// Outermost items only, so a folder and something inside it count once.
    public var bytes: Int64
}

/// Groups and filters the scan results for display. Doesn't change what is selected or moved.
public enum ItemGrouping {
    public static func groups(_ items: [ScannedTarget], by grouping: GroupBy, filter: ItemFilter = ItemFilter(),
                              selection: Set<String> = []) -> [ItemGroup] {
        let shown = items.filter { matches($0, filter, selection) }
            .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.id < $1.id }
        func group(_ id: String, _ title: String, _ icon: String?, _ members: [ScannedTarget]) -> ItemGroup {
            ItemGroup(id: id, title: title, icon: icon, items: members, bytes: TargetSet.totalBytes(members))
        }
        let groups: [ItemGroup]
        switch grouping {
        case .none:
            groups = [group("all", "All items", nil, shown)]
        case .safety:
            groups = [CleanupSafety.regenerable, .reviewRequired].map { safety in
                group(safety.label, safety.label, nil, shown.filter { $0.target.safety == safety })
            }
        case .category:
            groups = CleanupCategory.allCases
                .map { category in group(category.rawValue, category.rawValue, category.icon, shown.filter { $0.target.category == category }) }
                .sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.title < $1.title }
        }
        return groups.filter { !$0.items.isEmpty }
    }

    static func matches(_ item: ScannedTarget, _ filter: ItemFilter, _ selection: Set<String>) -> Bool {
        if filter.selectedOnly, !selection.contains(item.id) { return false }
        switch filter.safety {
        case .all: break
        case .regenerable: if item.target.safety != .regenerable { return false }
        case .reviewRequired: if item.target.safety != .reviewRequired { return false }
        }
        let text = filter.text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return true }
        return item.target.title.localizedCaseInsensitiveContains(text) || item.target.url.path.localizedCaseInsensitiveContains(text)
    }
}
