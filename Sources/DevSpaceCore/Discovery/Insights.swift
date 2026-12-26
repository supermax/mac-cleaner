import Foundation

/// A report-only finding: something using space that DevSpace explains but never removes itself.
/// DevSpace never runs `command` or `previewCommand`; the user may copy them.
public struct Insight: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let detail: String
    public let bytes: Int64?
    public let command: String?
    public let previewCommand: String?
    /// Shown above the command, always visible, and again before copying.
    public let warning: String?

    public init(id: String, title: String, detail: String, bytes: Int64?, command: String?, previewCommand: String?, warning: String?) {
        self.id = id
        self.title = title
        self.detail = detail
        self.bytes = bytes
        self.command = command
        self.previewCommand = previewCommand
        self.warning = warning
    }
}

public enum InsightProvider {
    static let runtimeWarning = "Permanently deletes this simulator runtime — it does not go to Trash. Any simulator running on it is shut down first. Simulators that use it stop working until you download the runtime again in Xcode › Settings › Components."
    static let unavailableWarning = "Permanently deletes every simulator device that your current Xcode can't run, including its installed apps, data and settings. This can't be undone."

    private struct Runtime: Decodable {
        let identifier: String
        let version: String?
        let platformIdentifier: String?
        let sizeBytes: Int64?
        let deletable: Bool?
        let state: String?
        let lastUsedAt: String?
    }

    private struct DeviceList: Decodable {
        struct Device: Decodable { let name: String; let udid: String? }
        let devices: [String: [Device]]
    }

    /// One insight per deletable runtime from `xcrun simctl runtime list -j`, largest first.
    public static func simulatorRuntimes(json: Data) -> [Insight] {
        guard let runtimes = try? JSONDecoder().decode([String: Runtime].self, from: json) else { return [] }
        return runtimes.values
            .filter { $0.deletable == true }
            .sorted { ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0) }
            .map { runtime in
                let platform = platformName(runtime.platformIdentifier)
                var detail = "Simulator runtime"
                if let state = runtime.state { detail += " · \(state)" }
                if let used = runtime.lastUsedAt.flatMap({ ISO8601DateFormatter().date(from: $0) }) {
                    detail += " · last used \(used.formatted(date: .abbreviated, time: .omitted))"
                }
                return Insight(
                    id: "runtime:\(runtime.identifier)",
                    title: "\(platform) \(runtime.version ?? "") simulator runtime",
                    detail: detail,
                    bytes: runtime.sizeBytes,
                    command: "xcrun simctl runtime delete \(runtime.identifier)",
                    previewCommand: "xcrun simctl runtime delete \(runtime.identifier) --dry-run",
                    warning: runtimeWarning)
            }
    }

    /// One insight listing the devices from `xcrun simctl list devices unavailable -j`, or nil if there are none.
    public static func unavailableDevices(json: Data) -> Insight? {
        guard let list = try? JSONDecoder().decode(DeviceList.self, from: json) else { return nil }
        let devices = list.devices.sorted { $0.key < $1.key }.flatMap { runtime, devices in
            devices.map { "\($0.name) (\(runtimeName(runtime)))" }
        }
        guard !devices.isEmpty else { return nil }
        return Insight(
            id: "simulators:unavailable",
            title: "\(devices.count) unavailable simulator device\(devices.count == 1 ? "" : "s")",
            detail: "Would be deleted: " + devices.joined(separator: ", "),
            bytes: nil,
            command: "xcrun simctl delete unavailable",
            previewCommand: nil,
            warning: unavailableWarning)
    }

    public static func trash(_ size: TrashSize) -> Insight? {
        guard case .bytes(let bytes) = size, bytes >= 1_000_000_000 else { return nil }
        return Insight(
            id: "trash",
            title: "Trash holds \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))",
            detail: "Items moved to Trash still use space until you empty it.",
            bytes: bytes, command: nil, previewCommand: nil, warning: nil)
    }

    /// Runs the read-only simctl listings (10 s timeout each) and checks the Trash.
    public static func collect() -> [Insight] {
        var insights: [Insight] = []
        if let data = run(["simctl", "runtime", "list", "-j"]) { insights += simulatorRuntimes(json: data) }
        if let data = run(["simctl", "list", "devices", "unavailable", "-j"]), let insight = unavailableDevices(json: data) {
            insights.append(insight)
        }
        if let insight = trash(DiskScanner.trashSize()) { insights.append(insight) }
        return insights
    }

    private final class Box: @unchecked Sendable { var data = Data() }

    private static func run(_ arguments: [String], timeout: TimeInterval = 10) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        // Drain the pipe on a plain thread so a large listing can't fill the pipe and stall the process.
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            box.data = output.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return nil
        }
        process.waitUntilExit()
        return process.terminationStatus == 0 ? box.data : nil
    }

    private static func platformName(_ identifier: String?) -> String {
        switch identifier {
        case "com.apple.platform.iphonesimulator": "iOS"
        case "com.apple.platform.appletvsimulator": "tvOS"
        case "com.apple.platform.watchsimulator": "watchOS"
        case "com.apple.platform.xrsimulator": "visionOS"
        default: "Simulator"
        }
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-16-0" → "iOS 16.0"
    private static func runtimeName(_ identifier: String) -> String {
        let last = identifier.split(separator: ".").last.map(String.init) ?? identifier
        let parts = last.split(separator: "-")
        guard let platform = parts.first, parts.count > 1 else { return last }
        return "\(platform) \(parts.dropFirst().joined(separator: "."))"
    }
}
