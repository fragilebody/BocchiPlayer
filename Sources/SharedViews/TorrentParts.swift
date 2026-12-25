//
//  TorrentParts.swift
//  BocchiPlayer
//
//  How a torrent is described in the list, and what is asked before it is removed.
//

import SwiftUI
import KitaCore
import TorrentKit

extension TorrentManager.Row {
    var magnet: String { TorrentRanker.magnet(hash: hash, name: name, trackers: TrackerScraper.defaultTrackers) }

    var tint: Color {
        if status.errorMessage != nil { return .red }
        if status.isPaused { return .gray }
        return status.progress >= 1 ? .green : .accentColor
    }

    var stateLabel: String {
        if let error = status.errorMessage { return error }
        if isWaiting { return "Waiting for Wi-Fi" }
        switch status.state {
        case .checkingFiles, .checkingResumeData: return "Checking"
        case .downloadingMetadata: return "Getting file list"
        case .downloading: return "\(Int(status.progress * 100))%"
        case .finished: return "Finished"
        case .seeding: return "Seeding"
        case .paused: return status.progress >= 1 ? "Done" : "Paused"
        }
    }
}

/// What the question before removing says.
struct TorrentRemoval {
    var rows: [TorrentManager.Row]
    /// Whether any of them knows its files. Without, there is nothing to choose.
    var hasFiles: Bool

    var isOne: Bool { rows.count == 1 }

    var title: String { isOne ? "Remove “\(rows[0].name)”?" : "Remove \(rows.count) torrents?" }

    var message: String {
        guard hasFiles else { return "Nothing was downloaded yet." }
        let bytes = rows.reduce(0) { $0 + $1.status.totalWantedDone }
        let size = bytes > 0 ? "\(isOne ? "It has" : "They have") \(bytes.formatted(.byteCount(style: .file))) on disk. " : ""
        return size + (isOne ? "Removing only the torrent stops downloading and sharing it, and leaves its files where they are. "
                             : "Removing only the torrents stops downloading and sharing them, and leaves their files where they are. ")
            + "Deleted files don't go to the Trash."
    }
}
