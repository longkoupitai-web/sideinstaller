import ActivityKit
import UIKit

/// Says how a background refresh ended, in the Dynamic Island and on the Lock
/// Screen. It reuses the install's Live Activity, so the widget extension draws
/// it as it is. Starting one from the background needs the intent to conform to
/// `LiveActivityIntent`.
@MainActor
enum RefreshResultActivity {

    static func show(success: Bool, detail: String) async {
        // In front, the app's own page already says so.
        guard UIApplication.shared.applicationState != .active,
              PairingLiveActivity.hasExtension,
              ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let title = success ? L("Refresh finished") : L("Refresh failed")
        let state = InstallActivityAttributes.ContentState(
            stage: success ? .installed : .stopped,
            title: title, detail: detail,
            symbol: success ? "checkmark" : "exclamationmark.triangle.fill",
            progress: 1)
        let content = ActivityContent(state: state, staleDate: nil)

        do {
            let activity = try Activity.request(attributes: InstallActivityAttributes(),
                                                content: content)
            announce(activity, content, title: title, detail: detail)
        } catch {
            Engine.shared.log("Refresh Live Activity: not started — \(error.localizedDescription)")
        }
    }
    /// Alerts once the action has returned. While it runs, the shortcut's own
    /// activity has the Dynamic Island and ours is only the small mark beside
    /// it, so this doesn't hold up the action.
    private static func announce(_ activity: Activity<InstallActivityAttributes>,
                                 _ content: ActivityContent<InstallActivityAttributes.ContentState>,
                                 title: String, detail: String) {
        let application = UIApplication.shared
        var id = UIBackgroundTaskIdentifier.invalid
        id = application.beginBackgroundTask(withName: "Refresh result") {
            application.endBackgroundTask(id)
            id = .invalid
        }
        Task { @MainActor in
            // Time for the shortcut's activity to leave.
            try? await Task.sleep(for: .seconds(4))
            // An alerting update is what opens the Dynamic Island.
            await activity.update(content, alertConfiguration: AlertConfiguration(
                title: "\(title)", body: "\(detail)", sound: .default))
            // The island shows it only while the activity is live.
            try? await Task.sleep(for: .seconds(6))
            // The Lock Screen keeps the card a while longer.
            await activity.end(content, dismissalPolicy: .after(.now + 15 * 60))
            if id != .invalid {
                application.endBackgroundTask(id)
                id = .invalid
            }
        }
    }
}
