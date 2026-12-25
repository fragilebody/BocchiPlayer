//
//  SaveWhenLeaving.swift
//  BocchiPlayer (iOS)
//
//  iOS ends an app in the background without a word, so what the Mac writes when it quits is written here as
//  the app is left: where the video is, and how far the torrents are. And again when a video stops while the
//  app is in the background (picture in picture closed, or the phone locked), as iOS may suspend it then.
//

import Combine
import KitaCore
import os
import UIKit

@MainActor
final class SaveWhenLeaving {
    static let shared = SaveWhenLeaving()

    private var subscriptions = Set<AnyCancellable>()
    private var saving: Task<Void, Never>?

    func start() {
        guard subscriptions.isEmpty else { return }
        let left = NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification).map { _ in }
        let stopped = AetherPlayer.shared.$playbackState
            .removeDuplicates()
            .filter { $0 == .paused || $0 == .stopped }
            .map { _ in }
        left.merge(with: stopped)
            // After the player has paused, and has the state it published.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                if UIApplication.shared.applicationState == .background { self?.save() }
            }
            .store(in: &subscriptions)
    }

    private func save() {
        let app = UIApplication.shared
        let previous = saving
        var time = UIBackgroundTaskIdentifier.invalid
        func giveBack() {
            guard time != .invalid else { return }
            app.endBackgroundTask(time)
            time = .invalid
        }
        time = app.beginBackgroundTask(withName: "Saving") { giveBack() }
        saving = Task {
            // One after the other: torrents are asked for their state once at a time.
            await previous?.value
            await PlaybackManager.shared.reportPosition()
            WatchHistory.shared.flush()
            await TorrentManager.shared.saveAll()
            Log.playback.notice("Saved while in the background")
            giveBack()
        }
    }
}
