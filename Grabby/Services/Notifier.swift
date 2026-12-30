//
//  Notifier.swift
//  Grabby
//
//  Local user notifications on download completion/failure (DownloadNotifying). On macOS the user
//  grants permission at first request; no special entitlement is needed for a Developer ID app.
//

import Foundation
import UserNotifications

struct UserNotificationNotifier: DownloadNotifying {

    /// Ask for permission once, early. Safe to call repeatedly.
    static func requestAuthorization() async {
        let center = UNUserNotificationCenter.current()
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    func notifyCompleted(title: String) async {
        await post(title: String(localized: "Download complete"), body: title)
    }

    func notifyFailed(title: String, message: String) async {
        // title + message are runtime values (the video title and a human error message), not
        // localizable text — only the static "Download failed" heading goes through the catalog.
        await post(title: String(localized: "Download failed"), body: "\(title) — \(message)")
    }

    func notifyBatchFinished(completed: Int, failed: Int) async {
        await post(title: String(localized: "Downloads finished"),
                   body: failed == 0 ? String(localized: "Completed: \(completed)")
                                     : String(localized: "Completed: \(completed) · Failed: \(failed)"))
    }

    func notifyQueueHeld(message: String) async {
        await post(title: String(localized: "Queue on hold"), body: message)
    }

    private func post(title: String, body: String) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        else { return }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try? await center.add(request)
    }
}
