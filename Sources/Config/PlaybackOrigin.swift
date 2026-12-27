//
//  PlaybackOrigin.swift
//  BocchiPlayer
//
//  The stats panel's section about where the playing video comes from: a torrent, an online stream or a file.
//

import Foundation
import KitaCore
import TorrentKit

enum PlaybackOrigin {
    static func install() {
        PlaybackStatsSource.section = { source in
            section(source, torrents: TorrentManager.shared.rows,
                    providers: StreamProviderStore.shared.streamingProviders.map { ($0.id, $0.manifest.name) })
        }
    }

    /// The first row says in a few words where it comes from; it is also shown in the overview.
    nonisolated static func section(_ source: PlaybackSource, torrents: [TorrentManager.Row],
                                    providers: [(id: String, name: String)]) -> StatsSection? {
        let id = source.sourceId ?? ""
        // "<hash>:<file>" for a torrent, also once its file is complete and read from disk.
        if let row = torrents.first(where: { id.hasPrefix($0.hash + ":") }) {
            return StatsSection("Torrent", torrent(row.status, isStreamed: source.input != nil))
        }
        if id.hasPrefix(MacLibrary.sourcePrefix) { return StatsSection("File", [StatsRow("From", "File on your Mac")]) }
        if source.input != nil { return StatsSection("Torrent", [StatsRow("From", "Torrent")]) }
        if source.url.isFileURL { return StatsSection("File", [StatsRow("From", "File on this Mac")]) }
        // "<provider>:<server>".
        guard let provider = providers.first(where: { id.hasPrefix($0.id + ":") }) else { return nil }
        return StatsSection("Stream", [
            StatsRow("From", provider.name),
            StatsRow("Server", String(id.dropFirst(provider.id.count + 1))),
            StatsRow("Kind", source.isHLS ? "HLS" : "Single file"),
        ].compactMap { $0 })
    }

    nonisolated private static func torrent(_ status: TorrentStatus, isStreamed: Bool) -> [StatsRow] {
        func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }
        let isDone = status.totalWanted > 0 && status.totalWantedDone >= status.totalWanted
        let done = status.totalWanted > 0 ? Double(status.totalWantedDone) / Double(status.totalWanted) : status.progress
        return [
            StatsRow("From", isStreamed && !isDone ? "Torrent" : "Torrent, on this Mac"),
            StatsRow("Downloaded", isDone ? "All \(bytes(status.totalWanted))"
                : "\(Int(done * 100)) % of \(bytes(status.totalWanted))"),
            isDone ? nil : StatsRow("Download", "\(bytes(Int64(status.downloadRate)))/s"),
            status.uploadRate > 0 ? StatsRow("Upload", "\(bytes(Int64(status.uploadRate)))/s") : nil,
            StatsRow("Connected", "\(status.peers) peers, \(status.seeds) of them seeds"),
            status.swarmSeeds.flatMap { StatsRow("In the swarm", "\($0) seeds, \(status.swarmPeers ?? 0) peers") },
            status.totalWasted > 0 ? StatsRow("Received twice or bad", bytes(status.totalWasted)) : nil,
            StatsRow("Problem", status.errorMessage, isWarning: true),
        ].compactMap { $0 }
    }
}
