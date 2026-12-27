import AppKit
import Combine
import DevSpaceCore
import ServiceManagement
import UserNotifications

/// Watches free space in the background and notifies when it runs low.
/// Scheduled checks may scan and notify, but never move anything to Trash.
@MainActor
final class StorageMonitor: ObservableObject {
    @Published var pressure: StoragePressure?
    @Published var lastCheck: Date?
    @Published var lastReclaimableBytes: Int64?
    @Published var trashSize: TrashSize?
    /// The real macOS permission, refreshed on each check and whenever the menu or Settings appears.
    @Published var authorizationStatus: UNAuthorizationStatus?
    /// The last post failure that wasn't about permission (shown as-is).
    @Published var lastPostError: String?
    @Published var loginItemError: String?
    /// Why the last folder chosen in Settings → Project folders wasn't added.
    @Published var projectRootError: String?
    @Published var settings: MonitorSettings {
        didSet {
            let validated = settings.validated()
            // Assigning inside didSet doesn't run didSet again, so carry on with the corrected values.
            if validated != settings { settings = validated }
            settings.save(to: defaults)
            if oldValue.checkIntervalMinutes != settings.checkIntervalMinutes { scheduleTimer() }
            if oldValue.dailyFullScan != settings.dailyFullScan { scheduleFullScan() }
            if oldValue.launchAtLogin != settings.launchAtLogin { applyLoginItem() }
            if oldValue.notificationsEnabled != settings.notificationsEnabled, settings.notificationsEnabled { askPermissionIfNeeded() }
            if oldValue.thresholds != settings.thresholds || oldValue.notificationsEnabled != settings.notificationsEnabled { checkNow() }
        }
    }

    private var defaults: UserDefaults { .standard }
    private var runner: MonitorRunner!
    private var timer: Timer?
    private var fullScanScheduler: NSBackgroundActivityScheduler?
    private var wakeObserver: NSObjectProtocol?
    private var itemsSubscription: AnyCancellable?
    private var started = false
    private var measuringTrash = false
    private var lastTrashMeasure: Date?

    init() {
        self.settings = MonitorSettings.load(from: .standard)
        runner = MonitorRunner(
            state: MonitorSettings.loadState(from: .standard),
            thresholds: { MonitorSettings.load(from: .standard).thresholds },
            readAvailable: { DiskScanner.storagePressure()?.availableBytes },
            post: { [weak self] level, available in
                let reclaimable = await self?.lastReclaimableBytes
                switch await NotificationService.post(level: level, availableBytes: available, reclaimableBytes: reclaimable) {
                case .success: return .success(())
                case .failure(let error): return .failure(MonitorPostFailure(reason: error.reason))
                }
            },
            save: { state in MonitorSettings.saveState(state, to: .standard) },
            isMuted: { [weak self] in await !(self?.settings.notificationsEnabled ?? false) })
    }

    var isBundled: Bool { NotificationService.isAvailable }

    /// What to tell the user about notifications, or nil when all is well.
    var notificationProblem: String? {
        guard settings.notificationsEnabled else { return nil }
        guard isBundled else { return "Notifications are available in the installed app." }
        switch authorizationStatus {
        case .denied: return "Notifications are off — turn them on in System Settings › Notifications › DevSpace"
        case .notDetermined: return "DevSpace hasn't been allowed to send notifications yet."
        default: return lastPostError
        }
    }

    /// Starts checks. Called once from the app delegate at launch, independent of any view.
    func start(observing model: CleanerViewModel) {
        guard !started else { return }
        started = true
        // Every completed scan updates the estimate, including one that found nothing (after a cleanup).
        // The first value is the empty list before any scan, which stays "unknown".
        itemsSubscription = model.$items.dropFirst().sink { [weak self] items in
            self?.update(from: items)
        }
        NotificationService.registerCategory()
        scheduleTimer()
        scheduleFullScan()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.runCheck(manual: false) }
        }
        askPermissionIfNeeded()
        runCheck(manual: false)
    }

    /// A manual check: ignores the 15-minute wait after a failed notification.
    func checkNow() { runCheck(manual: true) }

    /// Re-reads the permission; call when the menu or Settings appears.
    func refreshAuthorization() {
        Task { authorizationStatus = await NotificationService.authorizationStatus() }
    }

    /// Called with each completed window scan, so notifications can say how much is reclaimable.
    func update(from items: [ScannedTarget]) {
        lastReclaimableBytes = Self.reclaimable(items)
    }

    static func reclaimable(_ items: [ScannedTarget]) -> Int64 {
        TargetSet.totalBytes(items.filter { $0.target.safety == .regenerable && !$0.target.isReportOnly })
    }

    /// Asks once, outside any check. When the user allows it, check again so an owed alert goes out.
    private func askPermissionIfNeeded() {
        guard isBundled, settings.notificationsEnabled else { return }
        Task {
            guard await NotificationService.authorizationStatus() == .notDetermined else { return }
            let granted = await NotificationService.requestAuthorization()
            authorizationStatus = await NotificationService.authorizationStatus()
            if granted { checkNow() }
        }
    }

    private func runCheck(manual: Bool) {
        // Free space is a cheap volume query; the Trash walk happens off the main thread.
        pressure = DiskScanner.storagePressure(thresholds: settings.thresholds)
        Task {
            // Runs with alerts off too, so the level (and a recovery) is tracked; the runner then posts nothing.
            let outcome = await runner.check(ignoreBackoff: manual)
            if outcome.available != nil { lastCheck = .now }
            if outcome.posted != nil { lastPostError = nil }
            if let failure = outcome.failure, outcome.failure != NotificationError.notAuthorized(.denied).reason,
               failure != NotificationError.notAuthorized(.notDetermined).reason {
                lastPostError = failure
            }
            pressure = DiskScanner.storagePressure(thresholds: settings.thresholds)
            authorizationStatus = await NotificationService.authorizationStatus()
            measureTrash(force: manual)
        }
    }

    /// Walks the Trash at most every 30 minutes for scheduled checks (it can be large); "Check now" always does.
    private func measureTrash(force: Bool) {
        guard !measuringTrash else { return }
        if !force, let last = lastTrashMeasure, Date.now.timeIntervalSince(last) < 30 * 60 { return }
        measuringTrash = true
        lastTrashMeasure = .now
        Task.detached(priority: .utility) {
            let size = DiskScanner.trashSize()
            await MainActor.run { [weak self] in
                self?.trashSize = size
                self?.measuringTrash = false
            }
        }
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let interval = TimeInterval(settings.checkIntervalMinutes * 60)
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.runCheck(manual: false) }
        }
        timer?.tolerance = interval / 10
    }

    private func scheduleFullScan() {
        fullScanScheduler?.invalidate()
        fullScanScheduler = nil
        guard settings.dailyFullScan else { return }
        let scheduler = NSBackgroundActivityScheduler(identifier: "local.devspace.cleaner.fullscan")
        scheduler.repeats = true
        scheduler.interval = 24 * 3600
        scheduler.tolerance = 2 * 3600
        scheduler.qualityOfService = .utility
        // A Sendable weak box: Swift 6.1 (CI's Xcode 16) rejects sending a captured `weak self` var into MainActor.run.
        let ref = WeakMonitor(self)
        scheduler.schedule { completion in
            Task {
                let result = await ScanService.standard(settings: MonitorSettings.load(from: .standard), runningBundleIDs: RunningApps.bundleIDs(), includeInsights: false).run()
                await MainActor.run { ref.monitor?.lastReclaimableBytes = StorageMonitor.reclaimable(result.items) }
                completion(.finished)
            }
        }
        fullScanScheduler = scheduler
    }

    private func applyLoginItem() {
        guard isBundled else {
            loginItemError = "Launch at login is available in the installed app."
            return
        }
        do {
            if settings.launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
        }
    }

    func addProjectRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose folders that contain your projects. Only folders on this Mac's internal disk are scanned."
        guard panel.runModal() == .OK else { return }
        projectRootError = nil
        for url in panel.urls where !settings.projectRoots.contains(url.path) {
            if let reason = ProjectArtifactScanner.refusalReason(for: url) {
                projectRootError = reason
                continue
            }
            settings.projectRoots.append(url.path)
        }
    }

    func openNotificationSettings() {
        NSWorkspace.shared.open(NotificationService.settingsURL)
    }
}

/// Lets a background closure refer to the monitor without keeping it alive. Only read on the main actor.
private final class WeakMonitor: @unchecked Sendable {
    weak var monitor: StorageMonitor?
    init(_ monitor: StorageMonitor) { self.monitor = monitor }
}
