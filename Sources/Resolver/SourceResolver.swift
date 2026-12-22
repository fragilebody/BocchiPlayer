//
//  SourceResolver.swift
//  BocchiPlayer
//
//  Finds a torrent for an episode and turns it into something the player can play:
//
//  1. A torrent already chosen for this anime that has the episode (a batch) plays at once.
//  2. Otherwise every enabled source (`TorrentSearchSource`: Shiru extensions and Seanime anime-torrent
//     providers) is asked for the episode, the answers are merged and their peer counts scraped, and the best is played after a short
//     countdown in the picker, or the user picks one there.
//  3. The torrent is added, its file for the episode found, and streamed.
//

import Foundation
import os
import KitaCore
import TorrentKit

nonisolated enum SourceError: LocalizedError, Equatable {
    case noSources
    case nothingFound([String])
    case episodeNotInTorrent

    var errorDescription: String? {
        switch self {
        case .noSources: return "No torrent sources are set up. Add one in Settings ▸ Sources."
        case .nothingFound(let problems):
            return "No torrents were found for this episode." + (problems.isEmpty ? "" : "\n" + problems.joined(separator: "\n"))
        case .episodeNotInTorrent: return "The torrent doesn't have this episode."
        }
    }
}

/// What a search found.
struct SourceSearch: Sendable {
    /// The best first.
    var results: [TorrentResult]
    var best: TorrentResult?
    /// Sources that failed, with why.
    var problems: [String]
}

@MainActor
final class SourceResolver {
    static let shared = SourceResolver()

    private let torrents: TorrentService
    /// The sources to ask; every enabled one of either format, unless a test gives its own.
    private let sources: () -> [any TorrentSearchSource]
    /// Torrents played for each anime (info-hashes, newest first), to find its other episodes in.
    private var chosen: [Int: [ChosenTorrent]]
    /// A torrent picked on the anime's page for the next play of an episode.
    private var overrides: [String: TorrentResult] = [:]
    private let file: URL?

    struct ChosenTorrent: Codable, Hashable, Sendable {
        var hash: String
        var magnet: String
        var title: String
        var isBatch: Bool
    }

    /// - Parameter sources: The sources to ask (tests); every enabled one when nil. (Not a default
    ///   closure: default arguments are evaluated off the main actor.)
    init(torrents: TorrentService = .shared, sources: (() -> [any TorrentSearchSource])? = nil,
         file: URL? = SourceResolver.defaultFile) {
        self.torrents = torrents
        self.sources = sources ?? { TorrentSources.enabled }
        self.file = file
        if let file, let data = try? Data(contentsOf: file),
           let stored = try? JSONDecoder().decode([String: [ChosenTorrent]].self, from: data) {
            chosen = stored.compactMapKeys(Int.init)
        } else {
            chosen = [:]
        }
    }

    nonisolated static var defaultFile: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "BocchiPlayer", isDirectory: true)
            .appendingPathComponent("chosen-torrents.json")
    }

    /// The torrents played for `mediaId`, newest first.
    func torrents(for mediaId: Int) -> [ChosenTorrent] { chosen[mediaId] ?? [] }

    /// The titles of the torrents played, with what for.
    var pickedTitles: [(title: String, mediaId: Int)] {
        chosen.flatMap { mediaId, torrents in torrents.map { ($0.title, mediaId) } }
    }

    /// The next play of `episode` uses `result`.
    func override(_ result: TorrentResult, mediaId: Int, episode: Int) {
        overrides["\(mediaId):\(episode)"] = result
    }

    /// Whether a torrent was just picked for the next play of `episode`.
    func hasPick(mediaId: Int, episode: Int) -> Bool { overrides["\(mediaId):\(episode)"] != nil }

    /// The torrent a play of `episode` would go on with, when it still downloads that episode.
    func unfinishedTorrent(for media: ALMedia, episode: Int, zip: AniZipData?) -> String? {
        for known in torrents(for: media.id) {
            guard let handle = torrents.engine.torrent(infoHash: known.hash), handle.hasMetadata,
                  let file = mapFile(handle, media: media, episode: episode, zip: zip, numbered: true) else { continue }
            return file.progress < 1 ? known.hash : nil
        }
        return nil
    }

    // MARK: - Searching

    func search(media: ALMedia, episode: Int, zip: AniZipData?) async throws -> SourceSearch {
        let sources = sources()
        guard !sources.isEmpty else { throw SourceError.noSources }
        let preferences = BocchiSettings.sourcePreferences
        let request = TorrentSearchRequest(media: media, episode: episode, zip: zip, preferences: preferences)
        let (found, problems) = await Self.ask(sources, request)
        var results = TorrentRanker.dedupe(found)
        Log.playback.notice("Sources found \(results.count) torrents for \(media.id) episode \(episode); problems: \(problems.joined(separator: "; "), privacy: .public)")
        let hashes = results.map(\.hash)
        if !hashes.isEmpty {
            let started = ContinuousClock.now
            let counts = await TrackerScraper.scrape(infoHashes: hashes, timeout: .seconds(6))
            Log.playback.notice("Trackers counted \(counts.count) of \(hashes.count) torrents in \((ContinuousClock.now - started).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1))), privacy: .public)")
            results = TorrentRanker.applyScrape(results, counts.mapValues { ($0.seeders, $0.leechers, $0.downloads) })
        }
        results = TorrentRanker.ranked(results, preferences: preferences, sources: sources.map(\.id))
        return SourceSearch(results: results, best: results.first { $0.seeders > 0 }, problems: problems)
    }

    /// Every source's results, and why the failed ones failed. Every source starts at once and is
    /// awaited in turn. Not a task group: with main-actor children awaited on the main actor, an
    /// optimized build let the group's wait end before the sources answered (0 found at once), and
    /// a late answer then crashed the app.
    static func ask(_ sources: [any TorrentSearchSource], _ request: TorrentSearchRequest) async -> (results: [TorrentResult], problems: [String]) {
        let tasks = sources.map { source in (source.name, Task { @MainActor in try await source.search(request) }) }
        var found: [TorrentResult] = []
        var problems: [String] = []
        for (name, task) in tasks {
            do {
                let results = try await task.value
                Log.playback.notice("\(name, privacy: .public): \(results.count) results")
                found += results
            } catch {
                problems.append("\(name): \(ExtensionRuntime.describe(error))")
            }
        }
        return (found, problems)
    }

    // MARK: - Playing

    /// For `AnimeServer`, which runs off the main actor.
    static func resolve(media: ALMedia, episode: Int) async throws -> PlaybackSource {
        try await shared.playbackSource(for: media, episode: episode)
    }

    func playbackSource(for media: ALMedia, episode: Int) async throws -> PlaybackSource {
        let zip = await AnimeCatalog.shared.aniZip.data(anilistId: media.id, malId: media.idMal, needing: episode, needingIDs: true,
                                                        waitingAtMost: BocchiConstants.Cache.playbackDataWait)
        let key = "\(media.id):\(episode)"

        if let picked = overrides.removeValue(forKey: key) {
            return try await play(picked, media: media, episode: episode, zip: zip)
        }

        // A torrent already chosen for this anime (a batch) that has the episode.
        for known in torrents(for: media.id) {
            if let handle = torrents.engine.torrent(infoHash: known.hash), handle.hasMetadata,
               let file = mapFile(handle, media: media, episode: episode, zip: zip, numbered: true) {
                Log.playback.notice("Episode \(episode) from the torrent already chosen: \(known.title, privacy: .public)")
                let source = try torrents.playbackSource(for: handle, file: file, downloadOthers: downloadsOthers(handle))
                BufferingStatus.watch(handle, file: file)
                return source
            }
        }

        let count = sources().count
        Log.playback.notice("Searching \(count) sources for \(media.id) episode \(episode)")
        PlaybackManager.shared.preparationMessage = count == 1 ? "Searching for torrents…" : "Searching \(count) sources…"
        let search = try await search(media: media, episode: episode, zip: zip)
        guard !search.results.filter({ $0.seeders > 0 }).isEmpty || search.best != nil else {
            throw SourceError.nothingFound(search.problems)
        }
        let picked = try await TorrentPickerPresenter.shared.pick(media: media, episode: episode, search: search,
                                                                  autoplay: BocchiSettings.sourcePreferences.autoSelect)
        return try await play(picked, media: media, episode: episode, zip: zip)
    }

    private func play(_ result: TorrentResult, media: ALMedia, episode: Int, zip: AniZipData?) async throws -> PlaybackSource {
        let magnet = TorrentRanker.magnet(for: result, trackers: TrackerScraper.defaultTrackers)
        Log.playback.notice("Opening \(result.title, privacy: .public)")
        PlaybackManager.shared.preparationMessage = "Finding peers…"
        let watcher = Task { @MainActor [torrents] in
            // Peers turn up before the file list does.
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                if let handle = torrents.engine.torrent(infoHash: TorrentRanker.infoHash(fromMagnet: magnet) ?? result.hash) {
                    let status = handle.status
                    PlaybackManager.shared.preparationMessage = "Getting the file list · \(status.peers) peer\(status.peers == 1 ? "" : "s")"
                }
            }
        }
        defer { watcher.cancel() }
        let handle = try await torrents.open(.magnet(magnet))
        Log.playback.notice("Got the file list of \(result.title, privacy: .public): \(handle.files.count) files")
        guard let file = mapFile(handle, media: media, episode: episode, zip: zip) else {
            throw SourceError.episodeNotInTorrent
        }
        remember(ChosenTorrent(hash: handle.infoHash, magnet: magnet, title: result.title, isBatch: result.isBatch), for: media.id)
        TorrentLibrary.shared.note(handle: handle, mediaId: media.id, title: result.title)
        let source = try torrents.playbackSource(for: handle, file: file, downloadOthers: downloadsOthers(handle))
        BufferingStatus.watch(handle, file: file)
        return source
    }

    /// - Parameter numbered: The file's name must say it is `episode`; for a torrent chosen for another
    ///   episode, whose lone file would otherwise stand for any episode.
    private func mapFile(_ handle: TorrentHandle, media: ALMedia, episode: Int, zip: AniZipData?, numbered: Bool = false) -> TorrentFile? {
        let e = TorrentQueryBuilder.aniDBEpisode(media: media, episode: episode, zip: zip)
        return EpisodeFileMapper.file(for: episode, absolute: e?.absoluteEpisodeNumber, season: e?.seasonNumber,
                                      episodeCount: media.episodes ?? media.playableEpisodeCount,
                                      zeroEpisode: zip?.hasZeroEpisode ?? false,
                                      files: handle.files, torrentName: handle.status.name, numbered: numbered)
    }

    /// Whether playing from `handle` keeps its other files downloading: the setting, or a torrent kept on disk.
    private func downloadsOthers(_ handle: TorrentHandle) -> Bool {
        BocchiSettings.streamedDownload || TorrentLibrary.shared.isKept(handle.infoHash)
    }

    func rememberKept(handle: TorrentHandle, magnet: String, result: TorrentResult, mediaId: Int) {
        remember(ChosenTorrent(hash: handle.infoHash, magnet: magnet, title: result.title, isBatch: result.isBatch), for: mediaId)
    }

    private func remember(_ torrent: ChosenTorrent, for mediaId: Int) {
        var list = chosen[mediaId] ?? []
        list.removeAll { $0.hash == torrent.hash }
        list.insert(torrent, at: 0)
        chosen[mediaId] = Array(list.prefix(10))
        guard let file else { return }
        let data = try? JSONEncoder().encode(chosen.mapKeys(String.init))
        try? data?.write(to: file, options: .atomic)
    }
}

/// Shows the torrent's peers and speed over the player until the video starts.
@MainActor
enum BufferingStatus {
    private static var task: Task<Void, Never>?

    static func watch(_ handle: TorrentHandle, file: TorrentFile) {
        task?.cancel()
        guard file.progress < 1 else {
            PlaybackManager.shared.preparationMessage = nil
            return
        }
        let item = PlaybackManager.shared.currentItem?.id
        PlaybackManager.shared.preparationMessage = "Buffering…"
        task = Task { @MainActor in
            while !Task.isCancelled {
                let state = AetherPlayer.shared.playbackState
                guard PlaybackManager.shared.currentItem?.id == item, state == .loading || state == .idle else { break }
                let status = handle.status
                let speed = ByteCountFormatter.string(fromByteCount: Int64(status.downloadRate), countStyle: .file)
                PlaybackManager.shared.preparationMessage = "Buffering · \(status.peers) peer\(status.peers == 1 ? "" : "s") · \(speed)/s"
                try? await Task.sleep(for: .milliseconds(500))
            }
            if PlaybackManager.shared.currentItem?.id == item { PlaybackManager.shared.preparationMessage = nil }
        }
    }
}
