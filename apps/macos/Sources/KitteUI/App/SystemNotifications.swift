import Foundation
import OSLog
import UserNotifications

/// Chooses the notification poster for this process.
@MainActor
public enum NotificationPosterFactory {
    /// The system poster in a bundled app, else one that shows nothing
    /// (`UNUserNotificationCenter.current()` traps without a bundle identifier,
    /// as under `swift run`).
    ///
    /// - Parameter bundle: The main bundle.
    /// - Returns: The poster.
    public static func make(bundle: Bundle = .main) -> NotificationPoster {
        guard bundle.bundleIdentifier != nil else {
            return NoNotifications()
        }
        return SystemNotifications()
    }
}

/// Posts through `UNUserNotificationCenter`, with "Archive" and "Mark as Read"
/// actions; only created when the process has a bundle identifier.
@MainActor
public final class SystemNotifications: NSObject, NotificationPoster, UNUserNotificationCenterDelegate {
    /// The category of message notifications.
    static let messageCategory: String = "message"
    /// Where failures are logged (readable with `log show --predicate 'subsystem == "app.kitte.mail"'`).
    private static let log: Logger = Logger(subsystem: "app.kitte.mail", category: "notifications")

    /// Receives clicks and actions.
    private var handler: (@MainActor (NotificationAction, NotificationTarget?) -> Void)?

    /// Register the category and become the center's delegate.
    override init() {
        super.init()
        let center: UNUserNotificationCenter = UNUserNotificationCenter.current()
        let archive: UNNotificationAction = UNNotificationAction(
            identifier: NotificationAction.archive.rawValue, title: "Archive", options: [])
        let read: UNNotificationAction = UNNotificationAction(
            identifier: NotificationAction.markRead.rawValue, title: "Mark as Read", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.messageCategory, actions: [archive, read], intentIdentifiers: [])
        ])
        center.delegate = self
    }

    /// Ask for alert, sound and badge permission.
    ///
    /// - Returns: Whether alerts may be shown.
    public func requestAuthorization() async -> Bool {
        let center: UNUserNotificationCenter = UNUserNotificationCenter.current()
        do {
            // The badge option is what lets the dock badge show.
            if try await center.requestAuthorization(options: [.alert, .sound, .badge]) {
                return true
            }
        } catch {
            Self.log.error("notification permission request failed: \(String(describing: error), privacy: .public)")
        }
        // The request answers "no" while its prompt is unanswered; the settings say what holds now.
        let status: UNAuthorizationStatus = await center.notificationSettings().authorizationStatus
        switch status {
        case .authorized, .provisional:
            return true
        case .notDetermined, .denied:
            return false
        @unknown default:
            Self.log.error("unknown notification authorization status \(status.rawValue, privacy: .public)")
            return false
        }
    }

    /// Post a notification now.
    ///
    /// - Parameter notification: The notification.
    public func post(_ notification: MailNotification) async {
        let content: UNMutableNotificationContent = UNMutableNotificationContent()
        content.title = notification.title
        content.subtitle = notification.subtitle
        content.body = notification.body
        content.threadIdentifier = notification.threadIdentifier
        content.sound = .default
        if let target = notification.target {
            content.categoryIdentifier = Self.messageCategory
            content.userInfo = target.userInfo
        }
        let request: UNNotificationRequest = UNNotificationRequest(
            identifier: notification.identifier, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            Self.log.error("posting a notification failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Receive clicks and actions.
    ///
    /// - Parameter handler: The handler.
    public func setResponseHandler(_ handler: @escaping @MainActor (NotificationAction, NotificationTarget?) -> Void) {
        self.handler = handler
    }

    /// Show our notifications even while the app is active (the app already
    /// skips the conversation that is open).
    ///
    /// - Parameters:
    ///   - center: The center.
    ///   - notification: The notification.
    /// - Returns: Banner, list and sound.
    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// Route a click or action to the handler.
    ///
    /// - Parameters:
    ///   - center: The center.
    ///   - response: What the user did.
    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let identifier: String = response.actionIdentifier
        let target: NotificationTarget? = NotificationTarget(userInfo: response.notification.request.content.userInfo)
        let action: NotificationAction?
        switch identifier {
        case UNNotificationDefaultActionIdentifier:
            action = .open
        case NotificationAction.archive.rawValue:
            action = .archive
        case NotificationAction.markRead.rawValue:
            action = .markRead
        default:
            // Deliberate fallback: dismissals and unknown identifiers do nothing.
            action = nil
        }
        guard let action else {
            return
        }
        await MainActor.run {
            self.handler?(action, target)
        }
    }
}
