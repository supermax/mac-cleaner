import Foundation

public enum CleanupCategory: String, CaseIterable, Hashable, Identifiable, Sendable {
    case xcode = "Xcode"
    case simulators = "Simulators"
    case unity = "Unity"
    case android = "Android"
    case containers = "Containers"
    case ide = "IDEs"
    case aiAgents = "AI & agent apps"
    case packages = "Package caches"
    case languages = "Language tools"
    case virtualMachines = "Virtual machines"
    case browsers = "Browsers"
    case downloads = "Downloads"
    case projects = "Project build output"
    case apps = "Unused apps"
    case largeFiles = "Large files"
    case cloud = "Cloud drives"

    public var id: String { rawValue }
    public var icon: String {
        switch self {
        case .xcode: "hammer.fill"
        case .simulators: "iphone"
        case .unity: "cube.fill"
        case .android: "antenna.radiowaves.left.and.right"
        case .containers: "shippingbox.fill"
        case .ide: "chevron.left.forwardslash.chevron.right"
        case .aiAgents: "sparkles"
        case .packages: "shippingbox.fill"
        case .languages: "curlybraces"
        case .virtualMachines: "macbook.and.iphone"
        case .browsers: "globe"
        case .downloads: "arrow.down.circle.fill"
        case .projects: "folder.badge.gearshape"
        case .apps: "app.dashed"
        case .largeFiles: "doc.fill"
        case .cloud: "icloud"
        }
    }
    public var tint: String {
        switch self {
        case .xcode: "blue"
        case .simulators: "purple"
        case .unity: "orange"
        case .android: "green"
        case .containers: "teal"
        case .ide: "pink"
        case .aiAgents: "indigo"
        case .packages: "yellow"
        case .languages: "mint"
        case .virtualMachines: "red"
        case .browsers: "cyan"
        case .downloads: "indigo"
        case .projects: "brown"
        case .apps: "gray"
        case .largeFiles: "purple"
        case .cloud: "blue"
        }
    }
}

public enum CleanupSafety: Equatable, Sendable {
    case regenerable
    case reviewRequired

    public var label: String {
        switch self {
        case .regenerable: "Regenerable cache"
        case .reviewRequired: "Review required"
        }
    }
}

/// How a target is offered for cleanup.
public enum TargetExpansion: Sendable {
    /// The folder is one item.
    case whole
    /// Each direct child of the folder is its own item; the folder itself is never offered.
    case children
}

public struct CleanupTarget: Identifiable, Sendable {
    public var id: String
    public var title: String
    public var explanation: String
    public var relativePath: String
    public var category: CleanupCategory
    public var defaultSelected: Bool
    public var safety: CleanupSafety
    public var absolutePath: String?
    public var expansion: TargetExpansion
    /// Bundle-id prefixes of apps that should be quit before this target is moved.
    public var relatedBundleIDPrefixes: [String]
    /// Extra checks run when the confirmation opens. A list, so merging keeps every check.
    public var inUseChecks: [InUseCheck] = []
    /// Shown with its size only. It can't be ticked and is never moved to Trash; review it in Finder.
    public var isReportOnly: Bool = false
    /// When set, the item is preselected only if nothing inside it changed after this date
    /// (checked after measuring, so a recently used build folder stays unticked).
    public var selectOnlyIfUnchangedSince: Date?
    /// When set, the item is dropped if it measures smaller than this. Lets a scanner filter by size
    /// without measuring the item a second time.
    public var minimumBytes: Int64?

    public init(
        id: String,
        title: String,
        explanation: String,
        relativePath: String,
        category: CleanupCategory,
        defaultSelected: Bool,
        safety: CleanupSafety,
        absolutePath: String? = nil,
        expansion: TargetExpansion = .whole
    ) {
        self.id = id
        self.title = title
        self.explanation = explanation
        self.relativePath = relativePath
        self.category = category
        self.defaultSelected = defaultSelected
        self.safety = safety
        self.absolutePath = absolutePath
        self.expansion = expansion
        self.relatedBundleIDPrefixes = RunningAppMatcher.prefixes(for: category)
    }

    /// For `.children`, one unselected target per direct child (hidden files and `.localized` skipped),
    /// or the folder itself as a size-only item when it exists but can't be listed.
    /// For `.whole`, `[self]`.
    public func expanded() -> [CleanupTarget] {
        guard expansion == .children else { return [self] }
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } catch {
            // Missing folder: nothing to show. Existing but unreadable (e.g. privacy settings): show the
            // folder itself, size-only, so it is flagged as unreadable instead of silently disappearing.
            guard (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil else { return [] }
            var placeholder = self
            placeholder.isReportOnly = true
            placeholder.defaultSelected = false
            return [placeholder]
        }
        return entries
            .filter { $0.lastPathComponent != ".localized" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { child in
                CleanupTarget(
                    id: "\(id)/\(child.lastPathComponent)",
                    title: "\(title) · \(child.lastPathComponent)",
                    explanation: explanation,
                    relativePath: "",
                    category: category,
                    defaultSelected: false,
                    safety: safety,
                    absolutePath: child.path)
                .withChecks(from: self)
            }
    }

    private func withChecks(from parent: CleanupTarget) -> CleanupTarget {
        var copy = self
        copy.relatedBundleIDPrefixes = parent.relatedBundleIDPrefixes
        copy.inUseChecks = parent.inUseChecks
        return copy
    }

    public var url: URL {
        if let absolutePath { return URL(fileURLWithPath: absolutePath) }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: relativePath)
    }

    public static let defaults: [CleanupTarget] = [
        .init(id: "derived-data", title: "Derived Data", explanation: "Xcode build products, indexes, and logs. Recreated on the next build.", relativePath: "Library/Developer/Xcode/DerivedData", category: .xcode, defaultSelected: true, safety: .regenerable),
        .init(id: "xcode-docs", title: "Xcode Documentation Cache", explanation: "Downloaded documentation and search indexes. Xcode redownloads it as required.", relativePath: "Library/Developer/Shared/Documentation/DocSets", category: .xcode, defaultSelected: true, safety: .regenerable),
        .init(id: "xcode-archives", title: "Old Xcode Archives", explanation: "Archived app builds. Keep any archive you need for symbolication or export.", relativePath: "Library/Developer/Xcode/Archives", category: .xcode, defaultSelected: false, safety: .reviewRequired),
        .init(id: "device-support", title: "iOS Device Support", explanation: "Symbols copied from connected devices. Xcode downloads them again when required.", relativePath: "Library/Developer/Xcode/iOS DeviceSupport", category: .xcode, defaultSelected: true, safety: .regenerable),
        .init(id: "core-simulator", title: "CoreSimulator Data", explanation: "Installed simulator devices and their app data. This may remove simulator app state.", relativePath: "Library/Developer/CoreSimulator", category: .simulators, defaultSelected: false, safety: .reviewRequired),
        .init(id: "unity-cache", title: "Unity Asset Cache", explanation: "Unity's shared cache. Assets are reimported or downloaded as needed.", relativePath: "Library/Unity/cache", category: .unity, defaultSelected: true, safety: .regenerable),
        .init(id: "unity-package-cache", title: "Unity Package Cache", explanation: "Downloaded Unity packages. Projects restore packages from their manifests.", relativePath: "Library/Caches/com.unity3d.UnityEditor", category: .unity, defaultSelected: true, safety: .regenerable),
        .init(id: "gradle-cache", title: "Gradle Build Cache", explanation: "Android build dependencies and transforms. Gradle downloads them again if needed.", relativePath: ".gradle/caches", category: .android, defaultSelected: true, safety: .regenerable),
        .init(id: "gradle-distributions", title: "Gradle Distributions", explanation: "Downloaded Gradle versions. The wrapper downloads the required version again.", relativePath: ".gradle/wrapper/dists", category: .android, defaultSelected: true, safety: .regenerable),
        .init(id: "android-cache", title: "Android SDK Cache", explanation: "Temporary Android SDK downloads. The SDK manager recreates these files.", relativePath: ".android/cache", category: .android, defaultSelected: true, safety: .regenerable),
        .init(id: "android-avd", title: "Android Virtual Devices", explanation: "Android emulator images and device data. This may remove emulator state.", relativePath: ".android/avd", category: .android, defaultSelected: false, safety: .reviewRequired),
        .init(id: "google-cache", title: "Google IDE & Browser Cache", explanation: "Caches for Chrome and Android Studio. Browsing data, passwords, and projects are not included.", relativePath: "Library/Caches/Google", category: .browsers, defaultSelected: true, safety: .regenerable),
        .init(id: "safari-cache", title: "Safari Cache", explanation: "Browser cache only; saved passwords and bookmarks are unaffected.", relativePath: "Library/Caches/com.apple.Safari", category: .browsers, defaultSelected: true, safety: .regenerable),
        .init(id: "jetbrains-cache", title: "JetBrains IDE Cache", explanation: "Indexes and caches for Rider, IntelliJ, and other JetBrains tools. IDEs rebuild them.", relativePath: "Library/Caches/JetBrains", category: .ide, defaultSelected: true, safety: .regenerable),
        .init(id: "vscode-cache", title: "VS Code Cache", explanation: "Cached editor content and GPU data; extensions and settings are not included.", relativePath: "Library/Application Support/Code/Cache", category: .ide, defaultSelected: true, safety: .regenerable),
        .init(id: "vscode-cached-data", title: "VS Code Cached Data", explanation: "Regenerable Electron and extension cache data; settings and extensions are not included.", relativePath: "Library/Application Support/Code/CachedData", category: .ide, defaultSelected: true, safety: .regenerable),
        .init(id: "codex-desktop-cache", title: "Codex Desktop Cache", explanation: "Cached workspace metadata and update downloads. Your account, conversations, projects, and local source folders are not included.", relativePath: "Library/Caches/com.openai.codex", category: .aiAgents, defaultSelected: true, safety: .regenerable),
        .init(id: "codex-shared-cache", title: "Codex Shared Cache", explanation: "Cached Codex resources. The app recreates these files when required.", relativePath: "Library/Caches/Codex", category: .aiAgents, defaultSelected: true, safety: .regenerable),
        .init(id: "chatgpt-helper-cache", title: "ChatGPT Desktop Cache", explanation: "Temporary ChatGPT helper cache. Your account, conversations, and uploaded files are not included.", relativePath: "Library/Caches/ChatGPTHelper", category: .aiAgents, defaultSelected: true, safety: .regenerable),
        .init(id: "claude-desktop-cache", title: "Claude Desktop Cache", explanation: "Temporary Claude desktop cache and updater data. Your account, conversations, and projects are not included.", relativePath: "Library/Caches/com.anthropic.claudefordesktop", category: .aiAgents, defaultSelected: true, safety: .regenerable),
        .init(id: "claude-cli-cache", title: "Claude CLI Package Cache", explanation: "Downloaded Node.js support files for Claude CLI. They are restored automatically when needed.", relativePath: "Library/Caches/claude-cli-nodejs", category: .aiAgents, defaultSelected: true, safety: .regenerable),
        .init(id: "orca-cache", title: "Orca Cache", explanation: "Temporary Orca cache files. The app recreates them; workspace and account data are not included.", relativePath: "Library/Caches/com.stablyai.orca", category: .aiAgents, defaultSelected: true, safety: .regenerable),
        .init(id: "cursor-compile-cache", title: "Cursor Compile Cache", explanation: "Cached Cursor runtime compilation output. Cursor recreates it automatically.", relativePath: "Library/Caches/cursor-compile-cache", category: .aiAgents, defaultSelected: true, safety: .regenerable),
        .init(id: "npm-cache", title: "npm Cache", explanation: "Downloaded Node package tarballs. npm fetches packages again on demand.", relativePath: ".npm", category: .packages, defaultSelected: true, safety: .regenerable),
        .init(id: "yarn-cache", title: "Yarn Cache", explanation: "Downloaded Yarn packages. Yarn restores them from lockfiles and registries.", relativePath: "Library/Caches/Yarn", category: .packages, defaultSelected: true, safety: .regenerable),
        .init(id: "pnpm-store", title: "pnpm Package Store", explanation: "Shared downloaded package content. pnpm recreates it on the next install.", relativePath: "Library/pnpm/store", category: .packages, defaultSelected: true, safety: .regenerable),
        .init(id: "nuget-packages", title: "NuGet Global Packages", explanation: "Restorable .NET packages. NuGet downloads them again during restore.", relativePath: ".nuget/packages", category: .packages, defaultSelected: true, safety: .regenerable),
        .init(id: "cocoapods-cache", title: "CocoaPods Cache", explanation: "Downloaded pod archives. CocoaPods recreates this cache on the next install.", relativePath: "Library/Caches/CocoaPods", category: .packages, defaultSelected: true, safety: .regenerable),
        .init(id: "swiftpm-cache", title: "Swift Package Cache", explanation: "Cached Swift package repositories and artifacts. SwiftPM refetches them as needed.", relativePath: ".swiftpm/cache", category: .packages, defaultSelected: true, safety: .regenerable),
        .init(id: "cargo-cache", title: "Cargo Registry Cache", explanation: "Downloaded Rust crates. Cargo downloads them again during a build.", relativePath: ".cargo/registry/cache", category: .languages, defaultSelected: true, safety: .regenerable),
        .init(id: "pip-cache", title: "pip Cache", explanation: "Downloaded Python package wheels and archives. pip recreates this cache when needed.", relativePath: "Library/Caches/pip", category: .languages, defaultSelected: true, safety: .regenerable),
        .init(id: "go-build-cache", title: "Go Build Cache", explanation: "Compiled Go build objects. Go rebuilds them automatically.", relativePath: "Library/Caches/go-build", category: .languages, defaultSelected: true, safety: .regenerable),
        .init(id: "homebrew-cache", title: "Homebrew Downloads", explanation: "Downloaded formula bottles and source archives. Homebrew downloads them again if required.", relativePath: "Library/Caches/Homebrew", category: .languages, defaultSelected: true, safety: .regenerable),
        .init(id: "docker-logs", title: "Docker Desktop Logs", explanation: "Diagnostic logs from Docker Desktop. Containers, images, and volumes are not included.", relativePath: "Library/Containers/com.docker.docker/Data/log", category: .containers, defaultSelected: true, safety: .regenerable),
        .init(id: "docker-managed-data", title: "Docker Desktop Managed Data", explanation: "Docker images, containers, volumes, and VM disk data. Quit Docker first; removing it resets Docker Desktop.", relativePath: "Library/Containers/com.docker.docker/Data/vms", category: .containers, defaultSelected: false, safety: .reviewRequired),
        .init(id: "parallels-vms", title: "Parallels Virtual Machines", explanation: "Complete Parallels VM bundles. Remove only machines you no longer need.", relativePath: "Parallels", category: .virtualMachines, defaultSelected: false, safety: .reviewRequired, expansion: .children),
        .init(id: "virtualbox-vms", title: "VirtualBox VMs", explanation: "Complete VirtualBox VM images. Remove only machines you no longer need.", relativePath: "VirtualBox VMs", category: .virtualMachines, defaultSelected: false, safety: .reviewRequired, expansion: .children),
        .init(id: "vmware-vms", title: "VMware Virtual Machines", explanation: "Complete VMware VM bundles. Remove only machines you no longer need.", relativePath: "Documents/Virtual Machines.localized", category: .virtualMachines, defaultSelected: false, safety: .reviewRequired, expansion: .children),
        {
            var downloads = CleanupTarget(id: "downloads", title: "Downloads", explanation: "Everything in your Downloads folder. Shown for its size only: DevSpace never moves it to Trash. Open it in Finder to review what you still need.", relativePath: "Downloads", category: .downloads, defaultSelected: false, safety: .reviewRequired)
            downloads.isReportOnly = true
            return downloads
        }()
    ]

    /// Finds only known Unity/Xcode output inside the current user's temporary directory.
    /// It deliberately never exposes the complete macOS temporary tree as a cleanup target.
    public static func temporaryBuildArtifacts(in directory: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)) -> [CleanupTarget] {
        // NSTemporaryDirectory() is /var/folders/…, a symlink to /private/var/folders/…. Resolve with realpath:
        // URL.resolvingSymlinksInPath() strips the /private prefix again.
        guard let resolved = realpath(directory.path, nil) else { return [] }
        defer { free(resolved) }
        let temporaryDirectory = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        guard temporaryDirectory.path.hasPrefix("/private/var/folders/") else { return [] }
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: temporaryDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        return entries.compactMap { entry -> CleanupTarget? in
            let name = entry.lastPathComponent
            let kind: String
            let explanation: String
            if name.hasPrefix("Unity-iPhone-") && name.hasSuffix(".xcarchive") {
                kind = "Unity iOS Archive"
                explanation = "Temporary Xcode archive from a Unity iOS export. Keep it only if you need this build for export or crash symbolication."
            } else if name.hasPrefix("Unity-iPhone-") && name.hasSuffix("-export") {
                kind = "Unity iOS Export Folder"
                explanation = "Temporary exported IPA/distribution output from a Unity iOS build. Keep it only if this export is still needed."
            } else if name.hasPrefix("Unity-iPhone_") && name.hasSuffix(".xcdistributionlogs") {
                kind = "Unity iOS Distribution Log"
                explanation = "Xcode distribution logs from a Unity iOS build. Safe to remove once the export has been verified."
            } else if name.hasPrefix("ResultBundle_") && name.hasSuffix(".xcresult") {
                kind = "Xcode Test Result Bundle"
                explanation = "Temporary Xcode test result bundle. Keep it only if you need to inspect its test reports or attachments."
            } else {
                return nil
            }

            return CleanupTarget(
                id: "temporary-" + entry.path,
                title: kind + " · " + name.replacingOccurrences(of: "Unity-iPhone-", with: "").replacingOccurrences(of: "ResultBundle_", with: ""),
                explanation: explanation,
                relativePath: "",
                category: .xcode,
                defaultSelected: false,
                safety: .reviewRequired,
                absolutePath: entry.path
            )
        }
    }
}

public struct ScannedTarget: Identifiable, Sendable {
    public let target: CleanupTarget
    public let bytes: Int64
    public let lastModified: Date?
    /// False when part of the item couldn't be read. Such items are never preselected.
    public var isComplete: Bool
    /// Hard-linked files inside this item (`st_nlink > 1`) and their allocated sizes.
    public var sharedInodes: [InodeKey: Int64]
    /// True when there were too many hard-linked files to record them all.
    public var sharedInodesTruncated: Bool
    public var id: String { target.id }
    /// The item's path in comparable form (see `TargetSet.canonicalComponents`), worked out once.
    public let pathKey: [String]

    public init(target: CleanupTarget, bytes: Int64, lastModified: Date?, isComplete: Bool = true,
                sharedInodes: [InodeKey: Int64] = [:], sharedInodesTruncated: Bool = false) {
        self.target = target
        self.bytes = bytes
        self.lastModified = lastModified
        self.isComplete = isComplete
        self.sharedInodes = sharedInodes
        self.sharedInodesTruncated = sharedInodesTruncated
        self.pathKey = TargetSet.canonicalComponents(target.url.path)
    }

    public init(target: CleanupTarget, measurement: DiskMeasurement) {
        self.init(target: target, bytes: measurement.bytes, lastModified: measurement.lastModified, isComplete: measurement.isComplete,
                  sharedInodes: measurement.sharedInodes, sharedInodesTruncated: measurement.sharedInodesTruncated)
    }

    /// Bytes of hard-linked files: Trash frees these only when no other link remains.
    public var sharedBytes: Int64 { sharedInodes.values.reduce(0, +) }
}
