import Foundation
import UserNotifications
import DevSpaceCore

enum NotificationError: Error {
    case unavailable
    case notAuthorized(UNAuthorizationStatus)
    case postFailed(String)

    var reason: String {
        switch self {
        case .unavailable: "Notifications are available in the installed app."
        case .notAuthorized(.notDetermined): "DevSpace hasn't been allowed to send notifications yet."
        case .notAuthorized: "Notifications are off."
        case .postFailed(let message): "Couldn't show the notification: \(message)"
        }
    }
}

/// Posts low-storage notifications. Every call is a no-op without an app bundle (`swift run`),
/// because UNUserNotificationCenter crashes when there is no bundle identifier.
enum NotificationService {
    static let categoryID = "storage"
    static let openActionID = "open"
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!

    static var isAvailable: Bool { Bundle.main.bundleIdentifier != nil }

    static func registerCategory() {
        guard isAvailable else { return }
        let open = UNNotificationAction(identifier: openActionID, title: "Open DevSpace", options: [.foreground])
        let category = UNNotificationCategory(identifier: categoryID, actions: [open], intentIdentifiers: [])
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    static func authorizationStatus() async -> UNAuthorizationStatus {
        guard isAvailable else { return .denied }
        return await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    static func requestAuthorization() async -> Bool {
        guard isAvailable else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    static func title(for level: StoragePressure.Level) -> String {
        level == .urgent ? "Storage almost full" : "Running short of storage"
    }

    static func body(availableBytes: Int64, reclaimableBytes: Int64?) -> String {
        let format = { (bytes: Int64) in ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        var text = "\(format(availableBytes)) free on Macintosh HD."
        if let reclaimableBytes { text += " DevSpace found \(format(reclaimableBytes)) you can review." }
        return text
    }

    static func post(level: StoragePressure.Level, availableBytes: Int64, reclaimableBytes: Int64?) async -> Result<Void, NotificationError> {
        guard isAvailable else { return .failure(.unavailable) }
        // Never wait for the permission prompt here: this runs inside a monitor check, and an
        // unanswered prompt would hold every later check. StorageMonitor asks separately.
        let status = await authorizationStatus()
        guard status == .authorized || status == .provisional else { return .failure(.notAuthorized(status)) }

        let content = UNMutableNotificationContent()
        content.title = title(for: level)
        content.body = body(availableBytes: availableBytes, reclaimableBytes: reclaimableBytes)
        content.categoryIdentifier = categoryID
        content.sound = level == .urgent ? .default : nil
        let request = UNNotificationRequest(identifier: "storage-\(level.rawValue)", content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
            return .success(())
        } catch {
            return .failure(.postFailed(error.localizedDescription))
        }
    }
}
