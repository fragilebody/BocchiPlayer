//
//  ShownDownloads.swift
//  BocchiPlayer (iOS)
//
//  What the pages show of Keep on Disk. iOS's own card only appears once the app is left.
//

import Foundation
import KitaCore
import Observation
import TorrentKit

@MainActor
@Observable
final class ShownDownloads {
    static let shared = ShownDownloads()

    struct Summary: Equatable {
        /// Nil when there are several.
        var media: ALMedia?
        var title: String
        var percent: Int?
        var waitsFor: TorrentManager.Row.Wait?
        /// Per second, formatted.
        var rate: String?
        var timeLeft: String?
    }

    /// Apart from the rest, which changes every second: the tabs only follow this.
    private(set) var isDownloading = false
    /// Stays while the bar goes.
    private(set) var summary = Summary(title: "")
    /// By AniList id, those that aren't finished.
    private(set) var anime: [Int: AnimeDownload] = [:]

    @ObservationIgnored private var hashes: Set<String> = []
    /// What came in lately, evened out: the time left would jump about.
    @ObservationIgnored private var steadyRate = 0.0
    /// How many seconds data has come in for. It starts slowly, and would seem to take forever.
    @ObservationIgnored private var seconds = 0
    private static let settling = 10
    @ObservationIgnored private var media: ALMedia?

    func update(_ rows: [TorrentManager.Row]) {
        let anime = AnimeDownload.all(rows)
        if anime != self.anime { self.anime = anime }

        // At launch, files are looked through before it is known that all of them are there.
        let state = DownloadState(rows.filter { !TorrentManager.isChecking($0.status) }, following: hashes)
        if isDownloading == state.isDone { isDownloading = !state.isDone }
        guard !state.isDone else {
            hashes = []
            steadyRate = 0
            seconds = 0
            return
        }
        hashes = state.hashes
        if state.rate > 0 { seconds += 1 }
        // Before it has settled, the latest counts for most.
        let share = seconds <= Self.settling ? 0.5 : 0.1
        steadyRate = steadyRate * (1 - share) + Double(state.rate) * share
        // Not every second: it may read a file.
        if state.only?.mediaId != media?.id { media = state.only?.mediaId.flatMap { AnimeCatalog.shared.cached($0) } }
        let new = Summary(media: media,
                          title: media?.title.display(BocchiSettings.titleLanguage) ?? state.only?.name ?? "\(state.unfinished) Downloads",
                          percent: state.total > 0 ? Int(Double(state.done) / Double(state.total) * 100) : nil,
                          waitsFor: state.waitsFor,
                          rate: state.rate > 0 ? "\(Int64(state.rate).formatted(.byteCount(style: .file)))/s" : nil,
                          // With nothing coming in there may be no further update to take it back.
                          timeLeft: state.rate == 0 || seconds < Self.settling ? nil : DownloadState.timeLeft(bytes: state.left, rate: steadyRate))
        if new != summary { summary = new }
    }

    #if DEBUG
    /// `BOCCHI_SAMPLE_DOWNLOAD=<s>[:<anime ids>[:wifi|offline]]` shows made-up downloads that take that long, without a torrent,
    /// or that stop halfway for want of Wi-Fi or any network. As with real ones, there is no file list at first, and then no data.
    func runSample(_ entry: String) async {
        let parts = entry.split(separator: ":"), seconds = parts.first.flatMap { Double($0) } ?? 60
        let ids = parts.count > 1 ? parts[1].split(separator: ",").compactMap { Int($0) } : [154587]
        let size: Int64 = 1_400_000_000, start = ContinuousClock.now
        var share = 0.0
        while share < 1 {
            let wait: TorrentManager.Row.Wait? = share < 0.5 ? nil : parts.last == "wifi" ? .wifi : parts.last == "offline" ? .connection : nil
            if wait == nil { share = min((ContinuousClock.now - start) / .seconds(seconds), 1) }
            let elapsed = ContinuousClock.now - start, hasFiles = elapsed > .seconds(4), hasData = elapsed > .seconds(10)
            update(ids.map { id in
                TorrentManager.Row(hash: "sample-\(id)", name: "[Group] Sample \(id) [1080p]",
                                   status: TorrentStatus(name: "", state: share < 1 ? .downloading : .seeding, progress: hasData ? share : 0,
                                                         downloadRate: wait != nil || !hasData ? 0 : Int(Double(size) / seconds), totalWanted: hasFiles ? size : 0),
                                   mediaId: id, keep: true, savePath: .temporaryDirectory, waitsFor: wait)
            })
            try? await Task.sleep(for: .seconds(1))
        }
    }
    #endif
}
