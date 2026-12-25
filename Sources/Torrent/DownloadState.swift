//
//  DownloadState.swift
//  BocchiPlayer
//
//  How far the torrents being kept on disk are, all together: what iOS shows of them with the app left.
//

import Foundation
import TorrentKit

nonisolated struct DownloadState: Equatable, Sendable {
    /// All it is about, with those that finished since `following`.
    var hashes: Set<String> = []
    var unfinished = 0
    /// The one that isn't finished, when there is only one.
    var only: TorrentManager.Row?
    var done: Int64 = 0, total: Int64 = 0
    private var rate = 0
    private var isWaiting = false

    /// None is left to download. One the user paused isn't.
    var isDone: Bool { unfinished == 0 }

    init(_ rows: [TorrentManager.Row], following: Set<String> = []) {
        for row in rows where row.keep {
            let isFinished = !row.isNarrowed && (TorrentManager.isDone(row.status) || row.status.progress >= 1)
            let isGoing = !isFinished && (!row.status.isPaused || row.isWaiting)
            guard isGoing || isFinished && following.contains(row.hash) else { continue }
            hashes.insert(row.hash)
            done += row.status.totalWantedDone
            total += row.status.totalWanted
            guard isGoing else { continue }
            only = unfinished == 0 ? row : nil
            unfinished += 1
            rate += row.status.downloadRate
            isWaiting = isWaiting || row.isWaiting
        }
    }

    /// "42% · 3.1 MB/s"
    var subtitle: String {
        guard total > 0 else { return isWaiting ? "Waiting for Wi-Fi" : "Getting the file list" }
        let percent = "\(Int(Double(done) / Double(total) * 100))%"
        if isWaiting { return percent + " · Waiting for Wi-Fi" }
        return rate > 0 ? percent + " · \(Int64(rate).formatted(.byteCount(style: .file)))/s" : percent
    }
}
