//
//  BocchiSettings.swift
//  BocchiPlayer
//
//  BocchiPlayer's own settings (the player's are KitaCore's `SettingsStore`). Kept in UserDefaults;
//  code off the main actor reads them through the `nonisolated static` accessors.
//

import Foundation
import Combine
import SwiftUI
import KitaCore
import TorrentKit

/// A row on the home page.
nonisolated enum HomeSection: String, Codable, CaseIterable, Identifiable, Sendable {
    case continueWatching, nextUp, watching, planning, airingNow, trending, thisSeason, nextSeason, popular, recentlyCompleted

    var id: String { rawValue }

    var title: String {
        switch self {
        case .continueWatching: return "Continue Watching"
        case .nextUp: return "Next Up"
        case .watching: return "Watching"
        case .planning: return "Planning"
        case .airingNow: return "Airing Now"
        case .trending: return "Trending Now"
        case .thisSeason: return "Popular This Season"
        case .nextSeason: return "Upcoming Next Season"
        case .popular: return "All Time Popular"
        case .recentlyCompleted: return "Completed"
        }
    }

    /// Needs an AniList account.
    var needsAccount: Bool { [.watching, .planning, .recentlyCompleted].contains(self) }
}

/// Where Play gets an episode's video.
nonisolated enum EpisodeSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case torrents, online

    var id: String { rawValue }
    var title: String { self == .torrents ? "Torrents" : "Online streams" }
}

@MainActor
final class BocchiSettings: ObservableObject {
    static let shared = BocchiSettings()

    private let defaults: UserDefaults

    // Interface
    @Published var titleLanguage: TitleLanguage { didSet { save(titleLanguage.rawValue, .titleLanguage) } }
    /// The signed-in user's AniList scoring format, synced from `Viewer.mediaListOptions.scoreFormat`.
    @Published var scoreFormat: ALScoreFormat { didSet { save(scoreFormat.rawValue, .scoreFormat) } }
    @Published var showAdult: Bool { didSet { save(showAdult, .showAdult) } }
    @Published var hideSpoilerTags: Bool { didSet { save(hideSpoilerTags, .hideSpoilerTags) } }
    @Published var homeSections: [HomeSection] { didSet { save(homeSections.map(\.rawValue), .homeSections) } }

    // Torrents
    @Published var downloadFolderPath: String { didSet { save(downloadFolderPath, .downloadFolder); applyTorrentSettings() } }
    /// Keep files after the app quits (otherwise the torrent cache is cleared at launch).
    @Published var keepFiles: Bool { didSet { save(keepFiles, .keepFiles) } }
    /// Download the whole torrent (a batch's other episodes too) while streaming one file.
    @Published var streamedDownload: Bool { didSet { save(streamedDownload, .streamedDownload) } }
    @Published var downloadLimitMBps: Double { didSet { save(downloadLimitMBps, .downloadLimit); applyTorrentSettings() } }
    @Published var uploadLimitMBps: Double { didSet { save(uploadLimitMBps, .uploadLimit); applyTorrentSettings() } }
    @Published var maxConnections: Int { didSet { save(maxConnections, .maxConnections); applyTorrentSettings() } }
    @Published var seedingLimit: Int { didSet { save(seedingLimit, .seedingLimit); TorrentManager.shared.seedingLimitsChanged() } }
    /// Stop seeding a finished torrent once its upload/download ratio reaches this (0 for no limit).
    @Published var seedingRatioLimit: Double {
        didSet {
            if seedingRatioLimit < 0 { seedingRatioLimit = 0; return }
            save(seedingRatioLimit, .seedingRatioLimit)
            TorrentManager.shared.seedingLimitsChanged()
        }
    }
    @Published var listenPort: Int { didSet { save(listenPort, .listenPort); applyTorrentSettings() } }
    @Published var enableDHT: Bool { didSet { save(enableDHT, .enableDHT); applyTorrentSettings() } }
    @Published var enablePEX: Bool { didSet { save(enablePEX, .enablePEX); applyTorrentSettings() } }
    @Published var enableUTP: Bool { didSet { save(enableUTP, .enableUTP); applyTorrentSettings() } }
    @Published var extraTrackers: String { didSet { save(extraTrackers, .extraTrackers); applyTorrentSettings() } }

    // Sources
    /// What Play uses for an anime with no choice of its own (an anime streamed keeps streaming).
    @Published var episodeSource: EpisodeSource { didSet { save(episodeSource.rawValue, .episodeSource) } }
    @Published var autoSelectTorrent: Bool { didSet { save(autoSelectTorrent, .autoSelect) } }
    /// "2160", "1080", "720", "540", "480" or "" for any.
    @Published var preferredResolution: String { didSet { save(preferredResolution, .resolution) } }
    /// ISO 639-2 code of the audio language to prefer ("jpn" plays subbed releases).
    @Published var preferredAudio: String { didSet { save(preferredAudio, .preferredAudio) } }
    /// Release groups to prefer, comma-separated.
    @Published var preferredGroups: String { didSet { save(preferredGroups, .preferredGroups) } }
    /// The torrent sources' ids (`TorrentSearchSource.id`), the preferred first. One not in it comes after those that are.
    @Published var torrentSourceOrder: [String] { didSet { save(torrentSourceOrder, .torrentSourceOrder) } }
    /// How the torrent picker sorts, as last chosen there.
    @Published var torrentSort: TorrentSort { didSet { save(torrentSort.rawValue, .torrentSort) } }

    // Updates
    /// Automatically check GitHub Releases for newer versions on launch and once a day.
    @Published var autoCheckForUpdates: Bool { didSet { save(autoCheckForUpdates, .autoCheckForUpdates) } }
    /// Version string the user chose to skip during automatic checks (manual checks still show it).
    @Published var skippedUpdateVersion: String { didSet { save(skippedUpdateVersion, .skippedUpdateVersion) } }
    /// When BocchiPlayer last successfully checked for updates.
    @Published var lastUpdateCheck: Date? {
        didSet {
            if let lastUpdateCheck {
                defaults.set(lastUpdateCheck.timeIntervalSince1970, forKey: Key.lastUpdateCheck.rawValue)
            } else {
                defaults.removeObject(forKey: Key.lastUpdateCheck.rawValue)
            }
        }
    }

    // Notifications
    @Published var notifyNewEpisodes: Bool { didSet { save(notifyNewEpisodes, .notifyNewEpisodes) } }
    /// Dubbed releases too (AniSchedule's English dub feed), not only Japanese airings.
    @Published var notifyDubs: Bool { didSet { save(notifyDubs, .notifyDubs) } }
    /// Anime on the Planning list too, not only Watching and Rewatching.
    @Published var notifyPlanning: Bool { didSet { save(notifyPlanning, .notifyPlanning) } }
    @Published var rssFeeds: [String] { didSet { save(rssFeeds, .rssFeeds) } }

    private enum Key: String {
        case titleLanguage, scoreFormat, showAdult, hideSpoilerTags, homeSections
        case downloadFolder, keepFiles, streamedDownload, downloadLimit, uploadLimit, maxConnections, seedingLimit, seedingRatioLimit
        case listenPort, enableDHT, enablePEX, enableUTP, extraTrackers
        case autoSelect, resolution, preferredAudio, preferredGroups, episodeSource, torrentSourceOrder, torrentSort
        case notifyNewEpisodes, notifyDubs, notifyPlanning, rssFeeds
        case autoCheckForUpdates, skippedUpdateVersion, lastUpdateCheck
        case didApplyPlayerDefaults
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func value<T>(_ key: Key, _ fallback: T) -> T { defaults.object(forKey: key.rawValue) as? T ?? fallback }
        titleLanguage = TitleLanguage(rawValue: value(.titleLanguage, "romaji")) ?? .romaji
        scoreFormat = ALScoreFormat(rawValue: value(.scoreFormat, ALScoreFormat.point10.rawValue)) ?? .point10
        showAdult = value(.showAdult, false)
        hideSpoilerTags = value(.hideSpoilerTags, true)
        let sections = (value(.homeSections, [String]()) as [String]).compactMap(HomeSection.init(rawValue:))
        homeSections = sections.isEmpty ? HomeSection.allCases : sections
        downloadFolderPath = value(.downloadFolder, "")
        keepFiles = value(.keepFiles, false)
        streamedDownload = value(.streamedDownload, false)
        downloadLimitMBps = value(.downloadLimit, 0)
        uploadLimitMBps = value(.uploadLimit, 0)
        maxConnections = value(.maxConnections, 200)
        seedingLimit = value(.seedingLimit, 5)
        seedingRatioLimit = max(value(.seedingRatioLimit, 0.0), 0.0)
        listenPort = value(.listenPort, 0)
        enableDHT = value(.enableDHT, true)
        enablePEX = value(.enablePEX, true)
        enableUTP = value(.enableUTP, true)
        extraTrackers = value(.extraTrackers, "")
        autoSelectTorrent = value(.autoSelect, true)
        episodeSource = EpisodeSource(rawValue: value(.episodeSource, EpisodeSource.torrents.rawValue)) ?? .torrents
        preferredResolution = value(.resolution, "1080")
        preferredAudio = value(.preferredAudio, "jpn")
        preferredGroups = value(.preferredGroups, "")
        torrentSourceOrder = value(.torrentSourceOrder, [String]())
        torrentSort = TorrentSort(rawValue: value(.torrentSort, "")) ?? .best
        notifyNewEpisodes = value(.notifyNewEpisodes, true)
        notifyDubs = value(.notifyDubs, false)
        notifyPlanning = value(.notifyPlanning, false)
        rssFeeds = value(.rssFeeds, [String]())
        autoCheckForUpdates = value(.autoCheckForUpdates, true)
        skippedUpdateVersion = value(.skippedUpdateVersion, "")
        let lastCheckEpoch = defaults.object(forKey: Key.lastUpdateCheck.rawValue) as? TimeInterval
        lastUpdateCheck = lastCheckEpoch.map(Date.init(timeIntervalSince1970:))
    }

    /// Updates `scoreFormat` from AniList's `Viewer` response. Returns `true` if the format changed
    /// or was never recorded before (so callers can refresh cached lists to match the new scale).
    @discardableResult
    func syncScoreFormat(from viewer: ALViewer) -> Bool {
        let recorded = defaults.string(forKey: Key.scoreFormat.rawValue)
        let incoming = viewer.mediaListOptions?.format ?? .point10
        let changed = recorded != incoming.rawValue
        scoreFormat = incoming
        save(incoming.rawValue, .scoreFormat)
        return changed
    }

    func clearScoreFormat() {
        scoreFormat = .point10
        defaults.removeObject(forKey: Key.scoreFormat.rawValue)
    }

    /// KitaCore's player defaults, changed once for anime: watched at 85% (Shiru's default, the
    /// ending credits are long), and Japanese audio with English subtitles.
    func applyPlayerDefaultsOnce(_ store: SettingsStore) {
        guard !defaults.bool(forKey: Key.didApplyPlayerDefaults.rawValue) else { return }
        defaults.set(true, forKey: Key.didApplyPlayerDefaults.rawValue)
        store.player.markPlayedThreshold = 0.85
        if store.preferredAudioLang.isEmpty { store.preferredAudioLang = "jpn" }
        if store.preferredSubLang.isEmpty { store.preferredSubLang = "eng" }
    }

    // MARK: - Reading from anywhere

    nonisolated static var titleLanguage: TitleLanguage {
        TitleLanguage(rawValue: UserDefaults.standard.string(forKey: Key.titleLanguage.rawValue) ?? "") ?? .romaji
    }

    nonisolated static var showAdult: Bool { UserDefaults.standard.bool(forKey: Key.showAdult.rawValue) }

    nonisolated static var streamedDownload: Bool { UserDefaults.standard.bool(forKey: Key.streamedDownload.rawValue) }

    nonisolated static var downloadFolder: URL {
        let path = UserDefaults.standard.string(forKey: Key.downloadFolder.rawValue) ?? ""
        return path.isEmpty ? BocchiConstants.Torrent.defaultDownloadFolder : URL(fileURLWithPath: path, isDirectory: true)
    }

    nonisolated static var torrentSettings: TorrentSettings {
        let d = UserDefaults.standard
        func int(_ k: Key, _ f: Int) -> Int { d.object(forKey: k.rawValue) as? Int ?? f }
        func bool(_ k: Key, _ f: Bool) -> Bool { d.object(forKey: k.rawValue) as? Bool ?? f }
        func double(_ k: Key) -> Double { d.double(forKey: k.rawValue) }
        var s = TorrentSettings()
        s.listenPort = int(.listenPort, 0)
        s.enableDHT = bool(.enableDHT, true)
        s.enablePEX = bool(.enablePEX, true)
        s.enableUTP = bool(.enableUTP, true)
        s.maxConnections = int(.maxConnections, 200)
        s.downloadRateLimit = Int(double(.downloadLimit) * 1_048_576)
        s.uploadRateLimit = Int(double(.uploadLimit) * 1_048_576)
        let extra = (d.string(forKey: Key.extraTrackers.rawValue) ?? "")
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        s.extraTrackers = TrackerScraper.defaultTrackers + extra
        #if os(iOS)
        // Finding peers at home and opening the router's port need the local network, which iOS asks about.
        s.enableLSD = false
        s.enableUPnP = false
        #endif
        return s
    }

    nonisolated static var sourcePreferences: SourcePreferences {
        let d = UserDefaults.standard
        return SourcePreferences(
            resolution: d.object(forKey: Key.resolution.rawValue) as? String ?? "1080",
            audioLanguage: d.object(forKey: Key.preferredAudio.rawValue) as? String ?? "jpn",
            releaseGroups: (d.string(forKey: Key.preferredGroups.rawValue) ?? "")
                .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
            autoSelect: d.object(forKey: Key.autoSelect.rawValue) as? Bool ?? true
        )
    }

    // MARK: -

    private func save(_ value: Any, _ key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }

    private func applyTorrentSettings() {
        TorrentService.shared.apply(Self.torrentSettings)
        TorrentService.shared.downloadFolder = Self.downloadFolder
    }
}

/// How torrents are picked for an episode.
nonisolated struct SourcePreferences: Sendable, Equatable {
    var resolution: String
    var audioLanguage: String
    var releaseGroups: [String]
    var autoSelect: Bool
}
