//
//  DownloadState.swift
//  BocchiPlayer
//
//  How far the torrents being kept on disk are: all together, as iOS shows it with the app left and the bar over
//  the tabs with it open, and for each anime.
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
    /// Bytes per second.
    private(set) var rate = 0
    private(set) var isWaiting = false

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

nonisolated extension DownloadState {
    /// "34% · 6 MB/s · 4 min left", then with less of it for when there is no room. Never the same twice.
    static func details(percent: Int?, isWaiting: Bool, rate: String?, timeLeft: String?) -> [String] {
        let percent = percent.map { "\($0)%" }
        let lines: [[String?]] = if isWaiting {
            [[percent, "Waiting for Wi-Fi"], ["Waiting for Wi-Fi"]]
        } else if percent == nil {
            [["Starting…"]]
        } else {
            [[percent, rate, timeLeft], [percent, timeLeft], [percent]]
        }
        return lines.map { $0.compactMap(\.self).joined(separator: " · ") }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// "4 min left". Nil when it isn't known, or so long that it says nothing.
    static func timeLeft(bytes: Int64, rate: Double) -> String? {
        guard bytes > 0, rate >= 1000 else { return nil }
        let minutes = Int((Double(bytes) / rate / 60).rounded(.up))
        switch minutes {
        case ...1: return "1 min left"
        case ..<60: return "\(minutes) min left"
        case ..<(24 * 60): return minutes % 60 == 0 ? "\(minutes / 60) hr left" : "\(minutes / 60) hr \(minutes % 60) min left"
        default: return nil
        }
    }
}

/// How far what is kept of one anime is, until it is finished.
nonisolated struct AnimeDownload: Equatable, Sendable {
    enum State: Equatable, Sendable { case downloading, waiting, failed, paused }

    var state: State
    /// In whole percent, so that nothing is drawn anew for less. Nil without a file list.
    var percent: Int?

    /// By AniList id.
    static func all(_ rows: [TorrentManager.Row]) -> [Int: AnimeDownload] {
        let unfinished = rows.filter { row in
            row.keep && !TorrentManager.isChecking(row.status) && (row.isNarrowed || !TorrentManager.isDone(row.status) && row.status.progress < 1)
        }
        return Dictionary(grouping: unfinished.filter { $0.mediaId != nil }) { $0.mediaId! }.mapValues { rows in
            let total = rows.reduce(0) { $0 + $1.status.totalWanted }, done = rows.reduce(0) { $0 + $1.status.totalWantedDone }
            let states = rows.map { row -> State in
                if row.status.errorMessage != nil { return .failed }
                return row.isWaiting ? .waiting : row.status.isPaused ? .paused : .downloading
            }
            let state = [State.downloading, .waiting, .failed].first(where: states.contains) ?? .paused
            return AnimeDownload(state: state, percent: total > 0 ? Int(Double(done) / Double(total) * 100) : nil)
        }
    }
}
