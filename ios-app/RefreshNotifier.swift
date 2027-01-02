import UIKit
import UserNotifications

/// Keeps background refresh quiet: nothing while the last full refresh is
/// recent, then a few reminders and an icon badge that stays until one succeeds.
///
/// TEST BUILD: every interval is 10 seconds. Do not merge.
@MainActor
enum RefreshNotifier {

    private static let failedID = "refresh.failed"
    /// "refresh.overdue" is what earlier builds scheduled.
    private static let overdueIDs = ["refresh.overdue", "refresh.overdue.1",
                                     "refresh.overdue.2", "refresh.overdue.3"]
    private static let lastSuccessKey = "refreshNotifier.lastSuccess"
    private static let lastFailureKey = "refreshNotifier.lastFailureNotice"
    /// Real value: 4 days.
    private static let overdueAfter: TimeInterval = 10
    /// Real value: 1 day.
    private static let repeatEvery: TimeInterval = 10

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
                    .requestAuthorization(options: [.alert, .sound, .badge])
            }
        }
    }

    /// Silent while the last success is recent; later at most once per interval.
    static func failed(_ detail: String) async {
        let defaults = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        let lastSuccess = defaults.double(forKey: lastSuccessKey)
        if lastSuccess > 0, now - lastSuccess < overdueAfter {
            Engine.shared.log("Refresh notification: failure kept quiet, last success is recent — \(detail)")
            return
        }
        if now - defaults.double(forKey: lastFailureKey) < repeatEvery { return }
        defaults.set(now, forKey: lastFailureKey)
        await post(failedID, title: L("Refresh failed"), body: detail, trigger: nil)
    }

    /// Every app was refreshed: clear the warnings and the badge, and start
    /// the countdown again.
    static func succeeded() async {
        let defaults = UserDefaults.standard
        defaults.set(Date().timeIntervalSince1970, forKey: lastSuccessKey)
        defaults.removeObject(forKey: lastFailureKey)

        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: overdueIDs)
        center.removeDeliveredNotifications(withIdentifiers: [failedID] + overdueIDs)
        try? await center.setBadgeCount(0)

        for step in 1...3 {
            let last = step == 3
            await post("refresh.overdue.\(step)",
                       title: last ? L("Apps are about to expire") : L("Apps not refreshed lately"),
                       body: L("No refresh has succeeded for a while. Open SideInstaller and refresh before your apps expire."),
                       trigger: UNTimeIntervalNotificationTrigger(
                           timeInterval: overdueAfter + Double(step - 1) * repeatEvery, repeats: false))
        }
    }

    /// A request with the same identifier replaces the one before it.
    private static func post(_ id: String, title: String, body: String,
                             trigger: UNNotificationTrigger?) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.badge = 1
        do {
            try await UNUserNotificationCenter.current()
                .add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        } catch {
            Engine.shared.log("Refresh notification: not posted — \(error.localizedDescription)")
        }
    }
}
