import UIKit
import UserNotifications

/// Push-notification plumbing: the device token for the Windows monitor.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = NotificationHandler.shared
        return true
    }

    /// iPhone stays portrait, except while a chart is full screen (then it may turn sideways).
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        if UIDevice.current.userInterfaceIdiom == .pad { return .all }
        return OrientationLock.landscapeAllowed ? .allButUpsideDown : .portrait
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        MonitorStore.shared.deviceToken = deviceToken.map { String(format: "%02x", $0) }.joined()
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Usually the build lacks the Push Notifications capability; Settings → Alerts shows this.
        MonitorStore.shared.pushRegistrationError = error.localizedDescription
    }
}

/// Shows alerts while the app is open and opens the right trade when one is tapped.
/// Kept off the main actor because the notification center calls it from its own queue.
nonisolated final class NotificationHandler: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = NotificationHandler()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let entry = NotificationLog.entry(notification)
        Task { @MainActor in NotificationLog.shared.add(entry) }
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let tradeID = (response.notification.request.content.userInfo["tradeID"] as? String).flatMap(UUID.init(uuidString:))
        let entry = NotificationLog.entry(response.notification)
        Task { @MainActor in NotificationLog.shared.add(entry) }
        Task { @MainActor in
            if let tradeID { MonitorStore.shared.openTradeID = tradeID }
        }
        completionHandler()
    }
}

/// Lets a full-screen chart turn the iPhone sideways; everything else stays portrait.
@MainActor
enum OrientationLock {
    static var landscapeAllowed = false

    static func allowLandscape(_ on: Bool, rotateTo mask: UIInterfaceOrientationMask? = nil) {
        landscapeAllowed = on
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive })
                ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        for window in scene.windows {
            var vc = window.rootViewController
            while let current = vc {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                vc = current.presentedViewController
            }
        }
        let target = mask ?? (on ? nil : .portrait)
        if let target { scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { _ in } }
    }
}
