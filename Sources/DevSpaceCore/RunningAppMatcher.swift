import Foundation

/// Something that may be using a target right now, checked when the confirmation opens.
public enum InUseCheck: Sendable, Hashable {
    case unityProjectOpen(projectRoot: String)
}

public struct RunningApp: Sendable, Equatable {
    public let bundleID: String
    public let name: String?

    public init(bundleID: String, name: String?) {
        self.bundleID = bundleID
        self.name = name
    }
}

public enum RunningAppMatcher {
    /// Bundle-id prefixes and the display names shown for them.
    static let table: [(prefix: String, name: String)] = [
        ("com.apple.dt.Xcode", "Xcode"),
        ("com.apple.iphonesimulator", "Simulator"),
        ("com.unity3d.UnityEditor", "Unity"),
        ("com.google.android.studio", "Android Studio"),
        ("com.google.Chrome", "Google Chrome"),
        ("com.apple.Safari", "Safari"),
        ("com.microsoft.VSCode", "VS Code"),
        ("com.jetbrains.", "JetBrains IDE"),
        ("com.openai.codex", "Codex"),
        ("com.openai.chat", "ChatGPT"),
        ("com.anthropic.claudefordesktop", "Claude"),
        ("com.stablyai.orca", "Orca"),
        ("com.todesktop.230313mzl4w4u92", "Cursor"),
        ("com.docker.docker", "Docker Desktop"),
        ("com.parallels.", "Parallels Desktop"),
        ("org.virtualbox.", "VirtualBox"),
        ("com.vmware.fusion", "VMware Fusion"),
    ]

    public static func prefixes(for category: CleanupCategory) -> [String] {
        switch category {
        case .xcode: ["com.apple.dt.Xcode"]
        case .simulators: ["com.apple.iphonesimulator", "com.apple.dt.Xcode"]
        case .unity: ["com.unity3d.UnityEditor"]
        case .android: ["com.google.android.studio"]
        case .browsers: ["com.google.Chrome", "com.apple.Safari"]
        case .ide: ["com.microsoft.VSCode", "com.jetbrains."]
        case .aiAgents: ["com.openai.codex", "com.openai.chat", "com.anthropic.claudefordesktop", "com.stablyai.orca", "com.todesktop.230313mzl4w4u92"]
        case .containers: ["com.docker.docker"]
        case .virtualMachines: ["com.parallels.", "org.virtualbox.", "com.vmware.fusion"]
        // Discovered targets (projects, apps, large files, cloud) set their own prefixes.
        case .packages, .languages, .downloads, .projects, .apps, .largeFiles, .cloud: []
        }
    }

    /// Sorted, de-duplicated warnings for the given targets: running related apps, then open projects.
    public static func warnings(
        for targets: [CleanupTarget],
        running: [RunningApp],
        fileExists: (String) -> Bool = FileManager.default.fileExists(atPath:)
    ) -> [String] {
        var result = Set<String>()
        let prefixes = Set(targets.flatMap(\.relatedBundleIDPrefixes))
        for app in running {
            guard let prefix = prefixes.first(where: { app.bundleID.hasPrefix($0) }) else { continue }
            if let known = table.first(where: { $0.prefix == prefix }) {
                result.insert(known.name)
            } else {
                result.insert(app.name ?? app.bundleID)
            }
        }
        for check in Set(targets.flatMap(\.inUseChecks)) {
            switch check {
            case .unityProjectOpen(let root):
                let rootURL = URL(fileURLWithPath: root)
                if fileExists(rootURL.appending(path: "Temp/UnityLockfile").path) {
                    result.insert("Unity project \(rootURL.lastPathComponent) is open")
                }
            }
        }
        return result.sorted()
    }
}
