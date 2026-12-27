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

    /// Runs the read-only simctl listings (10 s timeout each) and, unless `includesTrash` is false (the scan
    /// measures it once itself), checks the Trash. Skips simctl when no
    /// Xcode with simctl is selected, so xcrun never shows the "install developer tools" prompt.
    public static func collect(
        developerDirectory: @Sendable () async -> String? = { await currentDeveloperDirectory() },
        run: @Sendable ([String]) async -> Data? = { await runProcess(executable: "/usr/bin/xcrun", arguments: $0, timeout: 10) },
        trash: @Sendable () -> TrashSize = { DiskScanner.trashSize() },
        includesTrash: Bool = true
    ) async -> [Insight] {
        var insights: [Insight] = []
        if await developerDirectory() != nil {
            if let data = await run(["simctl", "runtime", "list", "-j"]) { insights += simulatorRuntimes(json: data) }
            if let data = await run(["simctl", "list", "devices", "unavailable", "-j"]), let insight = unavailableDevices(json: data) {
                insights.append(insight)
            }
        }
        if includesTrash, let insight = self.trash(trash()) { insights.append(insight) }
        return insights
    }

    /// The selected developer folder if it contains simctl (a full Xcode), else nil.
    /// `xcode-select -p` only prints the setting; it never prompts.
    public static func currentDeveloperDirectory() async -> String? {
        guard let data = await runProcess(executable: "/usr/bin/xcode-select", arguments: ["-p"], timeout: 5),
              let path = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty,
              FileManager.default.isExecutableFile(atPath: path + "/usr/bin/simctl") else { return nil }
        return path
    }

    private final class Job: @unchecked Sendable {
        let process = Process()
        let lock = NSLock()
        var data = Data()
        var timedOut = false
    }

    /// Runs a command without blocking a thread while it runs. Returns its output, or nil if it failed to
    /// start, exited with an error, or ran past `timeout`. A command that ignores the stop request is
    /// killed `grace` seconds later, so nothing is left running.
    public static func runProcess(executable: String, arguments: [String], timeout: TimeInterval, grace: TimeInterval = 2) async -> Data? {
        let job = Job()
        job.process.executableURL = URL(fileURLWithPath: executable)
        job.process.arguments = arguments
        let output = Pipe()
        job.process.standardOutput = output
        job.process.standardError = FileHandle.nullDevice
        return await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            let finished = DispatchGroup()
            finished.enter() // process exit
            finished.enter() // output fully read
            job.process.terminationHandler = { _ in finished.leave() }
            do { try job.process.run() } catch {
                // Balance both entries: neither the exit nor the reader will ever leave.
                finished.leave()
                finished.leave()
                continuation.resume(returning: nil)
                return
            }
            // Read on a dispatch thread so a large listing can't fill the pipe and stall the process.
            DispatchQueue.global(qos: .utility).async {
                let data = output.fileHandleForReading.readDataToEndOfFile()
                job.lock.withLock { job.data = data }
                finished.leave()
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                guard job.process.isRunning else { return }
                job.lock.withLock { job.timedOut = true }
                job.process.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) {
                    if job.process.isRunning { kill(job.process.processIdentifier, SIGKILL) }
                }
            }
            finished.notify(queue: .global(qos: .utility)) {
                let (data, timedOut) = job.lock.withLock { (job.data, job.timedOut) }
                continuation.resume(returning: timedOut || job.process.terminationStatus != 0 ? nil : data)
            }
        }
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
