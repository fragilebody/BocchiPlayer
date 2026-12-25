//
//  ProbeSwitches.swift
//  BocchiPlayer (iOS)
//
//  Development switches for iOS only, beside `AppLaunch.runSwitches`.
//

#if DEBUG
import BackgroundTasks
import CoreGraphics
import Foundation
import KitaCore
import os
import TorrentKit
import UIKit

@MainActor
enum ProbeSwitches {
    private static let environment = ProcessInfo.processInfo.environment

    /// Before anything plays. `BOCCHI_BURN_SIGNS=1` (or 0) draws styled subtitles into the video frames. It is saved.
    /// `BOCCHI_MBPS=<n>` holds torrents back, for swarms faster than those of most episodes.
    static func prepare() {
        if let limit = environment["BOCCHI_MBPS"].flatMap(Double.init) {
            var settings = BocchiSettings.torrentSettings
            settings.downloadRateLimit = Int(limit * 1_000_000)
            TorrentService.shared.apply(settings)
        }
        if let burn = environment["BOCCHI_BURN_SIGNS"] { SettingsStore.shared.player.lockStyledASSToVideo = burn == "1" }
    }

    /// `BOCCHI_LANDSCAPE=1` turns the player as it opens; `BOCCHI_PIP_AFTER=<s>` opens picture in picture;
    /// `BOCCHI_ERROR_AFTER=<s>` says that something went wrong.
    static func run() async {
        if environment["BOCCHI_LANDSCAPE"] != nil {
            while AetherPlayer.shared.videoSize == .zero { try? await Task.sleep(for: .milliseconds(100)) }
            TouchPlayerPresenter.shared.setLandscape(true)
        }
        if let seconds = environment["BOCCHI_ERROR_AFTER"].flatMap(Double.init) {
            try? await Task.sleep(for: .seconds(seconds))
            AppState.shared.errorMessage = "This is a test."
        }
        if let seconds = environment["BOCCHI_PIP_AFTER"].flatMap(Double.init) {
            try? await Task.sleep(for: .seconds(seconds))
            Log.pip.notice("Opening picture in picture; possible: \(PIPManager.shared.isPossible)")
            PIPManager.shared.enterPIP()
        }
        if let speed = environment["BOCCHI_SCROLL_BENCH"].flatMap(Double.init) {
            // The rows are there by then.
            try? await Task.sleep(for: .seconds(6))
            TouchScrollBenchmark.shared.start(speed: speed)
        }
        if let then = environment["BOCCHI_THEN"] { await playNext(then) }
        if let magnet = environment["BOCCHI_KEEP_MAGNET"] { await keep(magnet) }
        if let seeks = environment["BOCCHI_SEEKS"] { await seek(seeks) }
    }

    /// `BOCCHI_THEN=<s>:<file>` plays another file of the app's folder that long after the above, over the first.
    /// With `:stop` behind it, the first is closed right before.
    private static func playNext(_ entry: String) async {
        let parts = entry.split(separator: ":").map(String.init)
        guard parts.count >= 2, let seconds = Double(parts[0]) else { return }
        try? await Task.sleep(for: .seconds(seconds))
        Log.playback.notice("Next probe: \(parts[1], privacy: .public)")
        if parts.last == "stop" { PlaybackManager.shared.stopPlayback() }
        PlaybackManager.shared.startPlayback(item: LocalFileID(path: URL.documentsDirectory.appending(path: parts[1]).path).item)
    }

    /// `BOCCHI_SEEKS=<after>:<to>,…` jumps to a time (s) that long after the picture came, and says how long
    /// the picture took to move on from there.
    private static func seek(_ list: String) async {
        let player = AetherPlayer.shared
        let launched = ContinuousClock.now
        func waitForPicture(past time: Double) async {
            while !(player.playbackState == .playing && player.currentTime > time) { try? await Task.sleep(for: .milliseconds(50)) }
        }
        await waitForPicture(past: 0.2)
        Log.playback.notice("Seek probe: picture \(launched.duration(to: .now), privacy: .public) after launch")
        for entry in list.split(separator: ",") {
            let parts = entry.split(separator: ":").compactMap { Double($0) }
            guard parts.count == 2 else { continue }
            try? await Task.sleep(for: .seconds(parts[0]))
            let start = ContinuousClock.now
            player.seek(to: parts[1])
            try? await Task.sleep(for: .milliseconds(200))
            await waitForPicture(past: parts[1] + 0.2)
            Log.playback.notice("Seek probe: to \(parts[1]) s took \(start.duration(to: .now), privacy: .public)")
        }
    }

    /// `BOCCHI_KEEP_MAGNET=<magnet>` downloads all of it and says how it goes, as a task that goes on once the app
    /// is left, unless `BOCCHI_KEEP_PLAIN=1`.
    private static func keep(_ magnet: String) async {
        do {
            let handle = try await TorrentService.shared.open(.magnet(magnet))
            handle.setPriorities(Array(repeating: .normal, count: (handle.files.map(\.index).max() ?? 0) + 1))
            var task: BGContinuedProcessingTask?
            if environment["BOCCHI_KEEP_PLAIN"] == nil {
                let id = "\(Bundle.main.bundleIdentifier ?? "").download.probe"
                let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { started in
                    MainActor.assumeIsolated {
                        task = started as? BGContinuedProcessingTask
                        Log.playback.notice("Keep probe: the task runs")
                        started.expirationHandler = { Log.playback.notice("Keep probe: the task was ended by iOS") }
                    }
                }
                let request = BGContinuedProcessingTaskRequest(identifier: id, title: "Keeping \(handle.status.name)", subtitle: "Starting…")
                request.strategy = .fail
                try BGTaskScheduler.shared.submit(request)
                Log.playback.notice("Keep probe: registered \(registered), submitted")
            }
            while true {
                let status = handle.status
                task?.progress.totalUnitCount = 1000
                task?.progress.completedUnitCount = Int64(status.progress * 1000)
                task?.updateTitle(task?.title ?? "", subtitle: "\(Int(status.progress * 100)) %")
                let state = ["active", "inactive", "background"][UIApplication.shared.applicationState.rawValue]
                Log.playback.notice("Keep probe: \(Int(status.progress * 1000)) ‰, \(status.downloadRate / 1000) KB/s, \(status.peers) peers, app \(state, privacy: .public)")
                if status.progress >= 1 { task?.setTaskCompleted(success: true); return }
                try await Task.sleep(for: .seconds(3))
            }
        } catch {
            Log.playback.error("Keep probe: \(error.localizedDescription, privacy: .public)")
        }
    }
}
#endif
