import Foundation
import UserNotifications

private final class ForegroundNotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}

@MainActor enum ResultNotifications {
    private static let presenter = ForegroundNotificationPresenter()

    static func configure() {
        UNUserNotificationCenter.current().delegate = presenter
    }

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false
    }

    static func copiedToClipboard() {
        post(title: "Copied to clipboard", body: "Refinery’s result is ready to paste.")
    }

    static func needsAttention(_ detail: String) {
        post(title: "Refinery needs attention", body: detail)
    }

    static func rawTranscriptCopied(reason: String) {
        Task {
            guard await requestPermission() else { return }
            post(title: "Raw dictation copied", body: "\(reason). Your words are on the clipboard, ready to paste.")
        }
    }

    static func originalSelectionCopied(reason: String) {
        Task {
            guard await requestPermission() else { return }
            post(title: "Original text copied", body: "\(reason). The selected text was not changed; the original is ready to paste.")
        }
    }

    private static func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        Task { try? await UNUserNotificationCenter.current().add(request) }
    }
}
