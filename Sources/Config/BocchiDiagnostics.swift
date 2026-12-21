//
//  BocchiDiagnostics.swift
//  BocchiPlayer
//
//  BocchiPlayer's part of Help ▸ Export Diagnostics… (KitaCore's `Diagnostics`): its settings,
//  sources and torrents, and the public issue tracker for Help ▸ Report an Issue….
//

import Foundation
import KitaCore
import TorrentKit

enum BocchiDiagnostics {
    static let issueURL = URL(string: "https://github.com/fragilebody/BocchiPlayer/issues/new")!

    static func install() {
        Diagnostics.issueURL = issueURL
        Diagnostics.appSection = { section() }
        if let token = TMDBClient.configuredToken { LogScrubber.register(token) }
        EngineLogFile.install()
    }

    /// Settings, sources and torrents, without addresses, file paths or tokens.
    static func section() -> [String: Any] {
        let settings = BocchiSettings.shared
        let sources = BocchiSettings.sourcePreferences
        let torrent = BocchiSettings.torrentSettings
        return [
            "titleLanguage": settings.titleLanguage.rawValue,
            "showAdult": BocchiSettings.showAdult,
            "streamedDownload": BocchiSettings.streamedDownload,
            "customDownloadFolder": BocchiSettings.downloadFolder != BocchiConstants.Torrent.defaultDownloadFolder,
            "seedingLimit": settings.seedingLimit,
            "seedingRatioLimit": settings.seedingRatioLimit,
            "sourcePreferences": [
                "resolution": sources.resolution,
                "audioLanguage": sources.audioLanguage,
                "releaseGroups": sources.releaseGroups,
                "autoSelect": sources.autoSelect,
            ] as [String: Any],
            "torrentSettings": [
                "listenPort": torrent.listenPort,
                "dht": torrent.enableDHT,
                "pex": torrent.enablePEX,
                "utp": torrent.enableUTP,
                "maxConnections": torrent.maxConnections,
                "downloadRateLimit": torrent.downloadRateLimit,
                "uploadRateLimit": torrent.uploadRateLimit,
                "extraTrackers": torrent.extraTrackers.count - TrackerScraper.defaultTrackers.count,
            ] as [String: Any],
            "sources": ExtensionStore.shared.enabledSources.map { "\($0.config.name) \($0.config.version)" },
            "episodeSource": settings.episodeSource.rawValue,
            // Settings values are left out: they can hold a provider's API key.
            "streamProviders": StreamProviderStore.shared.providers.map { provider in
                var entry: [String: Any] = ["id": provider.id, "name": provider.manifest.name,
                                            "version": provider.manifest.version, "enabled": provider.enabled]
                if let problem = StreamProviderStore.shared.problems[provider.id] { entry["problem"] = problem }
                return entry
            },
            "torrents": TorrentManager.shared.rows.map { torrentSummary($0) },
        ]
    }

    private static func torrentSummary(_ row: TorrentManager.Row) -> [String: Any] {
        let status = row.status
        return [
            "infoHash": row.hash,
            "name": row.name,
            "state": String(describing: status.state),
            "paused": status.isPaused,
            "progress": (status.progress * 1000).rounded() / 1000,
            "downloadRate": status.downloadRate,
            "peers": status.peers,
            "seeds": status.seeds,
            "keep": row.keep,
            "error": status.errorMessage ?? "",
        ]
    }
}
