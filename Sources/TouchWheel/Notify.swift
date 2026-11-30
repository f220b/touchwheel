import UserNotifications

/// Local notifications. Permission is requested the first time one is needed, not at launch.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    func post(_ title: String, _ body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }   // `swift run` has no bundle to notify from
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        Task {
            do {
                if try await center.requestAuthorization(options: [.alert]) { try await center.add(request) }
            } catch {
                log.error("notification: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // Show banners even though the app counts as active.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }
}
