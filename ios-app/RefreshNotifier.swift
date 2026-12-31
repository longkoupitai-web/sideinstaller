import UIKit
import UserNotifications

/// Keeps background refresh quiet: a notification only when it fails, or when
/// no full refresh has succeeded for a few days (the automation didn't run, or
/// iOS ended it before it could say anything).
@MainActor
enum RefreshNotifier {

    private static let failedID = "refresh.failed"
    private static let overdueID = "refresh.overdue"
    /// A free Apple ID's signature lasts 7 days, which leaves 3 to act.
    private static let overdueAfter: TimeInterval = 4 * 24 * 60 * 60

    private static var observer: NSObjectProtocol?

    /// iOS can only ask for permission with the app in front, so ask then,
    /// once an account is set up. Asking again after an answer does nothing.
    static func begin() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            guard UserDefaults.standard.bool(forKey: "hasCompletedAccountSetup") else { return }
            Task {
                _ = try? await UNUserNotificationCenter.current()
                    .requestAuthorization(options: [.alert, .sound])
            }
        }
    }

    static func failed(_ detail: String) async {
        await post(failedID, title: L("Refresh failed"), body: detail, trigger: nil)
    }

    /// Every app was refreshed: drop the old warnings and start the countdown
    /// again.
    static func succeeded() async {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [failedID, overdueID])
        await post(overdueID, title: L("Apps not refreshed lately"),
                   body: L("No refresh has succeeded for 4 days. Open SideInstaller and refresh before your apps expire."),
                   trigger: UNTimeIntervalNotificationTrigger(timeInterval: overdueAfter, repeats: false))
    }

    /// A request with the same identifier replaces the one before it.
    private static func post(_ id: String, title: String, body: String,
                             trigger: UNNotificationTrigger?) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        do {
            try await UNUserNotificationCenter.current()
                .add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        } catch {
            Engine.shared.log("Refresh notification: not posted — \(error.localizedDescription)")
        }
    }
}
