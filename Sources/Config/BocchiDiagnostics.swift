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
    /// Help ▸ Report an Issue… opens the repository's bug report template
    /// (`.github/ISSUE_TEMPLATE/bug_report.md`) with its Environment section filled in.
    static let issueReporter = IssueReporter(
        newIssueURL: URL(string: "https://github.com/fragilebody/BocchiPlayer/issues/new")!,
        template: "bug_report.md",
        body: bugReportBody)

    static func install() {
        Diagnostics.issueReporter = issueReporter
        Diagnostics.appSection = { section() }
        if let token = TMDBClient.configuredToken { LogScrubber.register(token) }
        EngineLogFile.install()
    }

    /// bug_report.md's sections (keep the two alike), filled in for this Mac.
    nonisolated static func bugReportBody(_ details: IssueDetails) -> String {
        """
        ## Environment
        - **BocchiPlayer version:** \(details.appVersion)
        - **macOS version:** \(details.macOS)
        - **Mac model / chip:** \(details.macModel) / \(details.chip)
        - **Upscaler setting:** \(details.upscaler)

        ## What happened?
        A clear description of the bug.

        ## Steps to reproduce
        1.
        2.
        3.

        ## Expected behavior
        What you expected to happen.

        ## Logs / Screenshots (optional)
        Attach the zip from **Help ▸ Export Diagnostics…** in BocchiPlayer by dragging it into this box. \
        It holds this run's logs, your player settings and recent crash reports, with tokens and your user name removed.
        """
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
            // Seanime extensions of both kinds.
            "streamProviders": StreamProviderStore.shared.providers.map { provider in
                var entry: [String: Any] = ["id": provider.id, "name": provider.manifest.name,
                                            "version": provider.manifest.version, "enabled": provider.enabled,
                                            "type": provider.manifest.type]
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
