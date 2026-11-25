import Foundation
import UserNotifications

/// Native macOS notification delivery via UNUserNotificationCenter (when running as a .app bundle)
/// with graceful fallback to osascript display notification when launched as a raw binary.
final class NotificationService: @unchecked Sendable {
    private let hasBundleId: Bool

    init() {
        self.hasBundleId = Bundle.main.bundleIdentifier != nil
        if hasBundleId {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    func showAlert(title: String, message: String) {
        if hasBundleId {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = message
            content.sound = .default
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        } else {
            sendViaOsascript(title: title, message: message)
        }
    }

    private func sendViaOsascript(title: String, message: String) {
        let safeTitle = title.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let safeMsg = message.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "display notification \"\(safeMsg)\" with title \"\(safeTitle)\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        try? process.run()
    }
}
