//
//  SampleTorrents.swift
//  BocchiPlayer
//
//  Development only: `BOCCHI_SAMPLE_TORRENTS=1` fills Torrents and Library with made-up torrents and
//  leaves the torrent session off, so those pages can be checked without touching real downloads.
//

#if DEBUG
import Foundation
import TorrentKit

enum SampleTorrents {
    static let rows: [TorrentManager.Row] = [
        row("sample-1", 154587, true, TorrentStatus(name: "[Group] Sousou no Frieren (01-28) [1080p][Batch]", state: .seeding, progress: 1,
                                                   uploadRate: 1_240_000, peers: 14, seeds: 3, totalDownloaded: 38_000_000_000,
                                                   totalUploaded: 51_000_000_000, totalWanted: 38_000_000_000)),
        row("sample-2", 130003, false, TorrentStatus(name: "[Group] Bocchi the Rock! - 05 [1080p]", state: .downloading, progress: 0.42,
                                                    downloadRate: 8_600_000, uploadRate: 210_000, peers: 61, seeds: 48,
                                                    totalDownloaded: 600_000_000, totalUploaded: 20_000_000, totalWanted: 1_430_000_000)),
        row("sample-3", 21, true, TorrentStatus(name: "[Group] ONE PIECE - 1180 [1080p]", state: .paused, isPaused: true, progress: 0.76,
                                               peers: 0, seeds: 0, totalDownloaded: 1_000_000_000, totalUploaded: 120_000_000,
                                               totalWanted: 1_310_000_000)),
        row("sample-4", nil, false, TorrentStatus(name: "A torrent whose tracker is gone", state: .downloading, progress: 0.1,
                                                 totalDownloaded: 90_000_000, totalWanted: 900_000_000,
                                                 errorMessage: "No space left on device")),
    ]

    static var videos: [TorrentManager.Video] {
        rows.flatMap { row in
            (files(of: row.hash) ?? []).map {
                TorrentManager.Video(path: row.savePath.appendingPathComponent($0.path).path, hash: row.hash, index: $0.index, size: $0.size,
                                     progress: $0.progress, mediaId: row.mediaId, isKept: row.keep, isChecking: false, isTorrentDone: row.status.progress >= 1, added: Date())
            }
        }
    }

    static func files(of hash: String) -> [TorrentFile]? {
        switch hash {
        case "sample-1":
            return (1...4).map {
                TorrentFile(index: $0 - 1, path: "[Group] Sousou no Frieren/[Group] Sousou no Frieren - 0\($0) [1080p].mkv",
                            size: 1_400_000_000, progress: 1)
            }
        case "sample-3":
            return [TorrentFile(index: 0, path: "[Group] ONE PIECE - 1180 [1080p].mkv", size: 1_310_000_000, progress: 0.76)]
        case "sample-2", "sample-4":
            return []
        default:
            return nil
        }
    }

    private static func row(_ hash: String, _ mediaId: Int?, _ keep: Bool, _ status: TorrentStatus) -> TorrentManager.Row {
        TorrentManager.Row(hash: hash, name: status.name, status: status, mediaId: mediaId, keep: keep,
                           savePath: FileManager.default.temporaryDirectory)
    }
}
#endif
