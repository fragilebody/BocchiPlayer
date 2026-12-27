//
//  DownloadTask.swift
//  BocchiPlayer (iOS)
//
//  Lets what is kept on disk go on downloading once the app is left. iOS shows how far it is as a Live Activity,
//  with a button to stop it, and may end it. The rest is then downloaded when the app is opened again.
//

import BackgroundTasks
import KitaCore
import os
import TorrentKit
import UIKit

@MainActor
final class DownloadTask {
    static let shared = DownloadTask()

    /// AltStore and the like add to the app's id when they sign it. iOS wants the one it has then, and Info.plist, which
    /// they leave as it is, allows everything that begins with ours.
    private let id = "\(Bundle.main.bundleIdentifier ?? "").download.keep"
    private var isRegistered = false
    private var isRequested = false
    private var task: BGContinuedProcessingTask?
    private var began = ContinuousClock.now
    /// The torrents it is about, also those that are finished by now.
    private var hashes: Set<String> = []
    var isRunning: Bool { task != nil }
    /// It began or ended.
    var onChange: () -> Void = {}

    /// One may be asked for without the user starting anything: once each time the app is opened, as they or iOS may
    /// have ended the last one while there was more to download.
    private var mayAskAgain = true

    func appOpened() {
        mayAskAgain = true
        // One that never began: asking again replaces it.
        if task == nil { isRequested = false }
    }

    /// Asks iOS for one, for all that is kept or copied and isn't finished. Only works with the app open.
    func start() {
        guard task == nil, !isRequested, UIApplication.shared.applicationState != .background else { return }
        if !isRegistered {
            // A second time for the same one would end the app.
            isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { started in
                MainActor.assumeIsolated { DownloadTask.shared.run(started) }
            }
        }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: "Keeping on Disk", subtitle: "Starting…")
        isRequested = true
        Task {
            do {
                try await BGTaskScheduler.shared.submitTaskRequest(request)
            } catch {
                // It downloads while the app is open.
                isRequested = false
                Log.playback.error("No background time for the download: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func run(_ started: BGTask) {
        isRequested = false
        guard let started = started as? BGContinuedProcessingTask else { return started.setTaskCompleted(success: false) }
        Log.playback.notice("Downloads may go on with the app left")
        task = started
        started.expirationHandler = { MainActor.assumeIsolated { DownloadTask.shared.end(success: false) } }
        hashes = []
        began = .now
        onChange()
        update(TorrentRunner.shared.downloads)
        // What it was asked for may be finished by now, and then nothing else would end it.
        Task {
            try? await Task.sleep(for: .seconds(6))
            if task === started { update(TorrentRunner.shared.downloads) }
        }
    }

    private func end(success: Bool) {
        guard let task else { return }
        Log.playback.notice("Background downloading \(success ? "is done" : "was ended by iOS or the user", privacy: .public)")
        self.task = nil
        onChange()
        // Held until it is saved.
        SaveWhenLeaving.shared.save()
        task.setTaskCompleted(success: success)
    }

    /// Every second: how far it is.
    func update(_ rows: [TorrentManager.Row]) {
        guard let task else {
            guard mayAskAgain, UIApplication.shared.applicationState == .active else { return }
            let state = DownloadState(rows.filter { !TorrentManager.isChecking($0.status) })
            guard !state.isDone, state.waitsFor == nil else { return }
            mayAskAgain = false
            return start()
        }
        let state = DownloadState(rows, following: hashes), hadAny = !hashes.isEmpty
        hashes = state.hashes
        guard !state.isDone else {
            // A torrent just added may not be among the rows yet. A finished copy no longer is.
            if hadAny || ContinuousClock.now - began > .seconds(5) { end(success: true) }
            return
        }
        // Bytes; without a file list there are none to count yet.
        task.progress.totalUnitCount = max(state.total, 1)
        task.progress.completedUnitCount = state.done
        let name = state.only.flatMap { row in
            row.mediaId.flatMap { AnimeCatalog.shared.cached($0)?.title.display(BocchiSettings.titleLanguage) } ?? row.name
        }
        task.updateTitle(name ?? "\(state.unfinished) Downloads", subtitle: state.subtitle)
    }
}
