//
//  AppNotifications.swift
//  BocchiPlayer
//
//  The system's notifications: new episodes (with a Play button) and finished downloads. Clicking an
//  episode's notification opens the anime's page; Play plays it.
//

import Foundation
import UserNotifications
#if os(macOS)
import AppKit
#endif
import KitaCore

@MainActor
final class AppNotifications: NSObject {
    static let shared = AppNotifications()

    private static let episodeCategory = "episode"
    private static let playAction = "play"

    private var authorized: Bool?

    /// At launch: the Play button, and this object answering clicks.
    func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let play = UNNotificationAction(identifier: Self.playAction, title: "Play", options: [.foreground])
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.episodeCategory, actions: [play], intentIdentifiers: [])])
    }

    private func ensureAuthorized() async -> Bool {
        if let authorized { return authorized }
        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        authorized = granted
        return granted
    }

    func post(id: String, title: String, body: String, category: String? = nil, userInfo: [String: String] = [:],
              imageURL: String? = nil) {
        Task {
            guard await ensureAuthorized() else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.userInfo = userInfo
            content.sound = .default
            if let category { content.categoryIdentifier = category }
            if let attachment = await Self.attachment(imageURL, id: id) { content.attachments = [attachment] }
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    func post(_ release: ReleaseWatcher.Release) {
        var info: [String: String] = [:]
        if let mediaId = release.mediaId { info["mediaId"] = String(mediaId) }
        if let episodeId = release.episodeId { info["episodeId"] = episodeId }
        if let magnet = release.magnet { info["magnet"] = magnet }
        let playable = release.magnet != nil || release.episodeId != nil
        post(id: release.id, title: release.title, body: release.detail, category: playable ? Self.episodeCategory : nil,
             userInfo: info, imageURL: release.coverURL)
    }

    func remove(id: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id, "\(id)-dub"])
    }

    func downloadFinished(_ title: String) {
        post(id: "download-\(title)", title: "Download finished", body: title)
    }

    /// The cover, saved where Notification Center can read it (it moves the file).
    private static func attachment(_ url: String?, id: String) async -> UNNotificationAttachment? {
        guard let url, let remote = URL(string: url),
              let (data, _) = try? await URLSession.shared.data(from: remote) else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(id).\(remote.pathExtension.isEmpty ? "jpg" : remote.pathExtension)")
        guard (try? data.write(to: file)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: "cover", url: file)
    }

    /// What a click does: Play plays (the torrent the item names, else the episode through the
    /// sources); anything else opens the anime.
    fileprivate func handle(action: String, info: [AnyHashable: Any]) {
        #if os(macOS)
        NSApp.activate()
        #endif
        let magnet = info["magnet"] as? String
        let episodeId = info["episodeId"] as? String
        let mediaId = (info["mediaId"] as? String).flatMap(Int.init)
        if action == Self.playAction || (action == UNNotificationDefaultActionIdentifier && mediaId == nil) {
            if let magnet { BocchiRouter.shared.play(magnet: magnet); return }
            if let episodeId { BocchiRouter.shared.play(episodeId: episodeId); return }
        }
        if let mediaId {
            BocchiNavigation.shared.section = .schedule
            BocchiNavigation.shared.show(mediaId: mediaId)
        }
    }
}

extension AppNotifications: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let action = response.actionIdentifier
        let info = response.notification.request.content.userInfo
        nonisolated(unsafe) let sendableInfo = info
        await MainActor.run { AppNotifications.shared.handle(action: action, info: sendableInfo) }
    }
}
