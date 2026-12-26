import AppKit
import DevSpaceCore
import ServiceManagement

/// Watches free space in the background and notifies when it runs low.
/// Scheduled checks may scan and notify, but never move anything to Trash.
@MainActor
final class StorageMonitor: ObservableObject {
    @Published var pressure: StoragePressure?
    @Published var lastCheck: Date?
    @Published var lastReclaimableBytes: Int64?
    @Published var trashSize: TrashSize?
    /// Shown in the menu bar and Settings while notifications can't be delivered.
    @Published var notificationProblem: String?
    @Published var loginItemError: String?
    @Published var settings: MonitorSettings {
        didSet {
            settings.save(to: defaults)
            if oldValue.checkIntervalMinutes != settings.checkIntervalMinutes { scheduleTimer() }
            if oldValue.dailyFullScan != settings.dailyFullScan { scheduleFullScan() }
            if oldValue.launchAtLogin != settings.launchAtLogin { applyLoginItem() }
            if oldValue.thresholds != settings.thresholds { checkNow() }
        }
    }

    private let defaults: UserDefaults
    private var runner: MonitorRunner!
    private var timer: Timer?
    private var fullScanScheduler: NSBackgroundActivityScheduler?
    private var wakeObserver: NSObjectProtocol?
    private var started = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.settings = MonitorSettings.load(from: defaults)
        let state = MonitorSettings.loadState(from: defaults)
        if state.lastFailureReason != nil { notificationProblem = state.lastFailureReason }
        runner = MonitorRunner(
            state: state,
            thresholds: { MonitorSettings.load(from: .standard).thresholds },
            readAvailable: { DiskScanner.storagePressure()?.availableBytes },
            post: { [weak self] level, available in
                let reclaimable = await self?.lastReclaimableBytes
                switch await NotificationService.post(level: level, availableBytes: available, reclaimableBytes: reclaimable) {
                case .success: return .success(())
                case .failure(let error): return .failure(MonitorPostFailure(reason: error.reason))
                }
            },
            save: { state in MonitorSettings.saveState(state, to: .standard) })
    }

    var isBundled: Bool { NotificationService.isAvailable }

    func start() {
        guard !started else { return }
        started = true
        NotificationService.registerCategory()
        scheduleTimer()
        scheduleFullScan()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.runCheck(manual: false) }
        }
        // Show free space right away; if a notification is due, posting asks for permission first.
        refreshReadings()
        runCheck(manual: false)
    }

    /// A manual check: ignores the 15-minute wait after a failed notification.
    func checkNow() { runCheck(manual: true) }

    /// Called with each completed window scan, so notifications can say how much is reclaimable.
    func update(from items: [ScannedTarget]) {
        lastReclaimableBytes = Self.reclaimable(items)
    }

    static func reclaimable(_ items: [ScannedTarget]) -> Int64 {
        items.filter { $0.target.safety == .regenerable && !$0.target.isReportOnly }.reduce(0) { $0 + $1.bytes }
    }

    private func refreshReadings() {
        pressure = DiskScanner.storagePressure(thresholds: settings.thresholds)
        trashSize = DiskScanner.trashSize()
    }

    private func runCheck(manual: Bool) {
        refreshReadings()
        Task {
            let outcome = await runner.check(ignoreBackoff: manual)
            refreshReadings()
            lastCheck = .now
            let pendingFailure = await runner.currentState.lastFailureReason
            if let failure = outcome.failure {
                notificationProblem = failure
            } else if outcome.posted != nil || pendingFailure == nil {
                notificationProblem = nil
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
        let thresholds = settings.thresholds
        scheduler.schedule { [weak self] completion in
            Task {
                let result = await ScanService(thresholds: thresholds).run()
                await MainActor.run { self?.lastReclaimableBytes = StorageMonitor.reclaimable(result.items) }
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

    func openNotificationSettings() {
        NSWorkspace.shared.open(NotificationService.settingsURL)
    }
}
