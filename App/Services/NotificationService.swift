import Foundation
import UserNotifications

protocol MovementNotificationDelivering: Sendable {
    func requestAuthorization() async -> Bool
    func send(title: String, body: String, identifier: String) async
}

final class NotificationService: NSObject, MovementNotificationDelivering, @unchecked Sendable {
    static var isAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private let lock = NSLock()
    private var delegateInstalled = false

    func requestAuthorization() async -> Bool {
        guard Self.isAppBundle else { return false }
        installDelegateIfNeeded()
        let center = UNUserNotificationCenter.current()
        do {
            return try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            return false
        }
    }

    func send(title: String, body: String, identifier: String) async {
        guard Self.isAppBundle else { return }
        installDelegateIfNeeded()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    private func installDelegateIfNeeded() {
        lock.lock()
        guard !delegateInstalled else {
            lock.unlock()
            return
        }
        delegateInstalled = true
        lock.unlock()
        UNUserNotificationCenter.current().delegate = self
    }
}

extension NotificationService: UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
