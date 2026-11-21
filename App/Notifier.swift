import AppKit
import UserNotifications

/// Posts a notification after each save or failure. Clicking it, or its "Im Finder zeigen" action,
/// reveals the saved file. Authorization is requested lazily on the first post.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private nonisolated static let savedCategory = "saved"
    private nonisolated static let revealAction = "reveal"
    private nonisolated static let pathKey = "path"

    private var authorizationRequested = false

    func notifySaved(url: URL) {
        post(title: "PDF gespeichert", body: url.lastPathComponent,
             category: Self.savedCategory, userInfo: [Self.pathKey: url.path])
    }

    func notifyFailed(message: String) {
        post(title: "Umwandlung fehlgeschlagen", body: message, category: nil, userInfo: [:])
    }

    private func post(title: String, body: String, category: String?, userInfo: [String: String]) {
        Task {
            let center = UNUserNotificationCenter.current()
            if !authorizationRequested {
                authorizationRequested = true
                let reveal = UNNotificationAction(identifier: Self.revealAction, title: "Im Finder zeigen")
                center.setNotificationCategories([
                    UNNotificationCategory(identifier: Self.savedCategory, actions: [reveal], intentIdentifiers: [])
                ])
                _ = try? await center.requestAuthorization(options: [.alert])
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.userInfo = userInfo
            if let category { content.categoryIdentifier = category }
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// Show the banner even though the app counts as frontmost right after a drop.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    /// Called off the main thread: hops to the main actor before touching NSWorkspace.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let identifier = response.actionIdentifier
        guard identifier == UNNotificationDefaultActionIdentifier || identifier == Self.revealAction,
              let path = response.notification.request.content.userInfo[Self.pathKey] as? String else { return }
        await MainActor.run {
            guard FileManager.default.fileExists(atPath: path) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }
}
