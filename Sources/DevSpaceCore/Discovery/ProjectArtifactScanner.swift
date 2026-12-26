import Foundation

/// Finds rebuildable build output inside project folders on the boot volume.
/// Only the artifact names below are ever offered; a project's source folders never are.
public struct ProjectArtifactScanner: Sendable {
    struct Kind: Sendable {
        let name: String
        let regenerable: [String]
        let reviewRequired: [String]
        let prefixes: [String]
        let explanation: @Sendable (String) -> String
    }

    static let editors = ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.jetbrains."]
    static let reviewExplanation = "May contain builds you still need. Check before moving to Trash."

    static let unity = Kind(
        name: "Unity", regenerable: ["Library", "Temp", "Obj", "Logs"], reviewRequired: ["Builds"],
        prefixes: ["com.unity3d.UnityEditor"],
        explanation: { artifact in
            switch artifact.lowercased() {
            case "library": "Unity re-imports all assets the next time the project opens (10–60 minutes for large projects). Project files are untouched."
            case "temp": "Temporary files Unity recreates while the project is open. Project files are untouched."
            case "obj": "Intermediate C# build output. Unity rebuilds it on the next compile (a few minutes)."
            default: "Editor and build logs. Unity writes new ones as needed."
            }
        })
    static let node = Kind(
        name: "Node", regenerable: ["node_modules", ".next"], reviewRequired: ["dist", "build", "out"], prefixes: editors,
        explanation: { $0 == "node_modules"
            ? "Installed packages. Run npm, yarn or pnpm install to restore them (usually 1–5 minutes, needs a download)."
            : "Next.js build cache. Recreated on the next build or dev run." })
    static let swift = Kind(
        name: "Swift", regenerable: [".build"], reviewRequired: ["build"], prefixes: ["com.apple.dt.Xcode"],
        explanation: { _ in "SwiftPM build products and fetched packages. Rebuilt on the next swift build (minutes; packages are downloaded again)." })
    static let gradle = Kind(
        name: "Gradle", regenerable: [".gradle"], reviewRequired: ["build"], prefixes: ["com.google.android.studio", "com.jetbrains."],
        explanation: { _ in "Project-level Gradle caches. Recreated on the next Gradle build (a few minutes)." })
    static let rust = Kind(
        name: "Rust", regenerable: ["target"], reviewRequired: [], prefixes: editors,
        explanation: { _ in "Cargo build output. Rebuilt on the next cargo build (can take several minutes)." })
    static let dotnet = Kind(
        name: ".NET", regenerable: [], reviewRequired: ["bin", "obj"], prefixes: editors,
        explanation: { _ in reviewExplanation })

    public let roots: [URL]
    public let maxDepth: Int
    public let staleDays: Int
    public let now: Date
    public let home: URL
    private let isOnBootVolume: @Sendable (URL) -> Bool

    public init(roots: [URL], maxDepth: Int = 6, staleDays: Int = 30, now: Date = .now,
                home: URL = FileManager.default.homeDirectoryForCurrentUser,
                isOnBootVolume: @escaping @Sendable (URL) -> Bool = VolumeFilter.isOnBootVolume) {
        self.roots = roots
        self.home = home
        self.maxDepth = maxDepth
        self.staleDays = staleDays
        self.now = now
        self.isOnBootVolume = isOnBootVolume
    }

    /// The usual developer folders that exist, used when no project roots are configured.
    public static func defaultRoots(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        ["Git", "Projects", "Developer", "Documents/GitHub"]
            .map { home.appending(path: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Folders that hold app or system data rather than projects. App-managed node_modules there
    /// would otherwise be offered as rebuildable.
    static let systemFolders = ["/System", "/Library", "/Applications", "/opt", "/usr", "/bin", "/sbin", "/private", "/cores"]

    /// Why `root` can't be a project folder, or nil if it can. Refused: the disk root, system
    /// folders, the home folder and its parents (the walk would reach ~/Library), and ~/Library itself.
    public static func refusalReason(for root: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let parts = root.standardizedFileURL.pathComponents
        let homeParts = home.standardizedFileURL.pathComponents
        func isInside(_ base: [String]) -> Bool { parts.count >= base.count && Array(parts.prefix(base.count)) == base }
        if parts.count <= 1 { return "The whole disk can't be a project folder." }
        if systemFolders.contains(where: { isInside(URL(fileURLWithPath: $0).pathComponents) }) {
            return "\(root.path) holds system or app files, not projects."
        }
        if homeParts.count >= parts.count, Array(homeParts.prefix(parts.count)) == parts {
            return "Choose the folder that holds your projects, not your whole home folder."
        }
        if isInside(homeParts + ["Library"]) { return "~/Library holds app data, not projects." }
        return nil
    }

    /// The configured roots that are allowed (see `refusalReason`).
    public var acceptedRoots: [URL] { roots.filter { Self.refusalReason(for: $0, home: home) == nil } }

    public func scan() -> [CleanupTarget] {
        var found: [String: CleanupTarget] = [:]
        var order: [String] = []
        for root in acceptedRoots { walk(root, depth: 0, root: root, found: &found, order: &order) }
        return order.compactMap { found[$0] }
    }

    private var cutoff: Date { now.addingTimeInterval(-Double(staleDays) * 86_400) }

    private func walk(_ dir: URL, depth: Int, root: URL, found: inout [String: CleanupTarget], order: inout [String]) {
        guard depth <= maxDepth, isOnBootVolume(dir) else { return }
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        guard let children = try? manager.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }
        let names = Set(children.map(\.lastPathComponent))

        let isUnity = names.contains("Assets") && names.contains("ProjectSettings")
        var kinds: [Kind] = []
        if isUnity { kinds.append(Self.unity) }
        if names.contains("package.json") { kinds.append(Self.node) }
        if names.contains("Package.swift") || names.contains(where: { $0.hasSuffix(".xcodeproj") }) { kinds.append(Self.swift) }
        if names.contains("build.gradle") || names.contains("build.gradle.kts") { kinds.append(Self.gradle) }
        if names.contains("Cargo.toml") { kinds.append(Self.rust) }
        // Unity generates .csproj files at its root; those are not separate .NET projects.
        if !isUnity, names.contains(where: { $0.hasSuffix(".csproj") }) { kinds.append(Self.dotnet) }

        var artifactNames = Set<String>()
        if !kinds.isEmpty {
            let active = lastActive(project: dir, markers: children.filter { markerNames.contains($0.lastPathComponent) || $0.lastPathComponent.hasSuffix(".xcodeproj") || $0.lastPathComponent.hasSuffix(".csproj") }, root: root)
            for kind in kinds {
                for child in children {
                    let values = try? child.resourceValues(forKeys: Set(keys))
                    guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                    let name = child.lastPathComponent
                    let regenerable = kind.regenerable.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
                    let review = kind.reviewRequired.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
                    guard regenerable || review else { continue }
                    artifactNames.insert(name)
                    let path = child.path
                    // A name that is regenerable for one kind but review-required for another stays review-required.
                    if let existing = found[path], existing.safety == .reviewRequired || review == false { continue }
                    if found[path] == nil { order.append(path) }
                    found[path] = makeTarget(child, project: dir, kind: kind, regenerable: regenerable && !review, lastActive: active)
                }
            }
        }

        for child in children {
            let name = child.lastPathComponent
            guard !artifactNames.contains(name), !name.hasPrefix(".") else { continue }
            let values = try? child.resourceValues(forKeys: Set(keys))
            guard values?.isDirectory == true, values?.isSymbolicLink != true, values?.isPackage != true else { continue }
            walk(child, depth: depth + 1, root: root, found: &found, order: &order)
        }
    }

    private let markerNames: Set<String> = ["Assets", "ProjectSettings", "package.json", "Package.swift", "build.gradle", "build.gradle.kts", "Cargo.toml"]

    /// Newest of the nearest .git/HEAD and .git/index, and the marker files.
    /// The artifact's own newest change is applied after measuring (see `selectOnlyIfUnchangedSince`).
    private func lastActive(project: URL, markers: [URL], root: URL) -> Date? {
        var candidates = markers
        var dir = project
        while true {
            let git = dir.appending(path: ".git")
            if FileManager.default.fileExists(atPath: git.path) {
                candidates += [git.appending(path: "HEAD"), git.appending(path: "index")]
                break
            }
            if dir.path == root.path || dir.pathComponents.count <= 1 { break }
            dir = dir.deletingLastPathComponent()
        }
        return candidates
            .compactMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }
            .max()
    }

    private func makeTarget(_ artifact: URL, project: URL, kind: Kind, regenerable: Bool, lastActive: Date?) -> CleanupTarget {
        let projectName = project.lastPathComponent
        let name = artifact.lastPathComponent
        let stale = lastActive.map { $0 < cutoff } ?? false
        var explanation = regenerable ? kind.explanation(name) : Self.reviewExplanation
        if let lastActive {
            explanation += " Last active \(lastActive.formatted(.relative(presentation: .named)))."
        }
        var target = CleanupTarget(
            id: "project:\(artifact.path)",
            title: "\(projectName) · \(name)",
            explanation: explanation,
            relativePath: "",
            category: .projects,
            defaultSelected: regenerable && stale,
            safety: regenerable ? .regenerable : .reviewRequired,
            absolutePath: artifact.path)
        target.relatedBundleIDPrefixes = kind.prefixes
        if kind.name == Self.unity.name { target.inUseChecks = [.unityProjectOpen(projectRoot: project.path)] }
        if regenerable { target.selectOnlyIfUnchangedSince = cutoff }
        return target
    }
}
