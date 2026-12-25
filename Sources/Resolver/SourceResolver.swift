//
//  SourceResolver.swift
//  BocchiPlayer
//
//  Finds a torrent for an episode and turns it into something the player can play:
//
//  1. A torrent already chosen for this anime that has the episode (a batch) plays at once.
//  2. Otherwise every enabled source (`TorrentSearchSource`: Shiru extensions and Seanime anime-torrent
//     providers) is asked for the episode (`SourceSearch`), the answers are merged and their peer counts scraped, and the best is
//     played after a short countdown in the picker, or the user picks one there. Slow answers join the picker's list.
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

@MainActor
final class SourceResolver {
    static let shared = SourceResolver()

    private let torrents: TorrentService
    /// The sources to ask; every enabled one of either format, unless a test gives its own.
    private let sources: () -> [any TorrentSearchSource]
    private let aniZip: () -> AniZipClient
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

    /// - Parameters:
    ///   - sources: The sources to ask (tests); every enabled one when nil. (Not a default closure: default
    ///     arguments are evaluated off the main actor.)
    ///   - aniZip: Tests; the app's when nil.
    init(torrents: TorrentService = .shared, sources: (() -> [any TorrentSearchSource])? = nil, aniZip: AniZipClient? = nil,
         file: URL? = SourceResolver.defaultFile) {
        self.aniZip = { aniZip ?? AnimeCatalog.shared.aniZip }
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
        #if DEBUG
        if let folder = DebugLibrary.folder { return folder.appendingPathComponent("chosen-torrents.json") }
        #endif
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

    /// The torrent a play of `episode` would go on with, when it still downloads that episode. Not one that hasn't
    /// looked at what is on disk yet: a file that is there may be all it needs.
    func unfinishedTorrent(for media: ALMedia, episode: Int, zip: AniZipData?) -> String? {
        knownTorrent(for: media, episode: episode, zip: zip).flatMap { $0.file.progress < 1 && !$0.handle.status.isUnchecked ? $0.handle.infoHash : nil }
    }

    // MARK: - Searching

    /// The search, once it has something to play or every source is done. It may still be going on.
    func search(media: ALMedia, episode: Int, zip: AniZipData?) async throws -> SourceSearch {
        let sources = sources()
        guard !sources.isEmpty else { throw SourceError.noSources }
        let request = TorrentSearchRequest(media: media, episode: episode, zip: zip, preferences: BocchiSettings.sourcePreferences)
        let search = SourceSearch(sources, request, avoiding: gaveNothing)
        await search.untilReady()
        Log.playback.notice("Sources found \(search.results.count) torrents for \(media.id) episode \(episode)\(search.isComplete ? "" : ", more to come", privacy: .public)")
        return search
    }

    /// The last search made for an episode, for a while: the next episode's is made before it plays, and
    /// another torrent may be wanted for the one playing.
    private var kept: (key: String, search: SourceSearch, made: Date)?
    private static let searchKeptFor: TimeInterval = 600

    /// The one kept before goes on: something may wait for it.
    func keep(_ search: SourceSearch, mediaId: Int, episode: Int) { kept = ("\(mediaId):\(episode)", search, Date()) }

    /// Whether `search` may be wanted again. It goes on after the picker closed, or what the slower sources
    /// find would be missing then.
    func keeps(_ search: SourceSearch) -> Bool { kept?.search === search }

    func keptSearch(mediaId: Int, episode: Int) -> SourceSearch? {
        guard let kept, kept.key == "\(mediaId):\(episode)", kept.search.best != nil, !kept.search.isCancelled,
              Date().timeIntervalSince(kept.made) < Self.searchKeptFor else { return nil }
        return kept.search
    }

    /// The torrents the user left because they gave nothing. For this run only: they may be back tomorrow.
    private var gaveNothing: Set<String> = []

    /// Another torrent was picked instead of `hash`, which gave nothing: other episodes aren't streamed from it
    /// any more, and it isn't what plays by itself while there is another.
    func giveUp(_ hash: String) { gaveNothing.insert(hash) }

    /// Searches for an episode that will probably play next. The search is kept for when it does.
    /// - Returns: The torrent to prepare. Nil when a torrent here has the episode, or none is picked automatically.
    func searchAhead(media: ALMedia, episode: Int) async throws -> TorrentResult? {
        let zip = await aniZip().data(anilistId: media.id, malId: media.idMal, needing: episode, needingIDs: true,
                                                        waitingAtMost: BocchiConstants.Cache.playbackDataWait)
        let key = "\(media.id):\(episode)"
        guard overrides[key] == nil, knownTorrent(for: media, episode: episode, zip: zip) == nil else { return nil }
        let search = try await search(media: media, episode: episode, zip: zip)
        await search.untilComplete()
        keep(search, mediaId: media.id, episode: episode)
        nextKey = key
        return BocchiSettings.sourcePreferences.autoSelect ? search.best : nil
    }

    /// The episode `kept` was made for ahead of time.
    private var nextKey: String?

    /// A torrent already chosen for this anime (a batch) that has the episode.
    private func knownTorrent(for media: ALMedia, episode: Int, zip: AniZipData?) -> (handle: TorrentHandle, file: TorrentFile, title: String)? {
        for known in torrents(for: media.id) {
            if let handle = torrents.engine.torrent(infoHash: known.hash), handle.hasMetadata,
               let file = mapFile(handle, media: media, episode: episode, zip: zip, numbered: true),
               file.progress >= 1 || !gaveNothing.contains(handle.infoHash) {
                return (handle, file, known.title)
            }
        }
        return nil
    }

    // MARK: - Playing

    /// For `AnimeServer`, which runs off the main actor.
    static func resolve(media: ALMedia, episode: Int, request: PlaybackRequest) async throws -> PlaybackSource {
        try await shared.playbackSource(for: media, episode: episode, request: request)
    }

    /// - Parameter request: Where the player will start, and which start of the player asks.
    func playbackSource(for media: ALMedia, episode: Int, request: PlaybackRequest) async throws -> PlaybackSource {
        let startSeconds = request.startPositionSeconds, attempt = BufferingStatus.Attempt(generation: request.generation)
        BufferingStatus.begin(attempt)
        let zip = await aniZip().data(anilistId: media.id, malId: media.idMal, needing: episode, needingIDs: true,
                                                        waitingAtMost: BocchiConstants.Cache.playbackDataWait)
        // A newer attempt may be for the same episode, and what was picked is for that one.
        guard attempt.isCurrent else { throw CancellationError() }
        let key = "\(media.id):\(episode)"

        if let picked = overrides.removeValue(forKey: key) {
            return try await play(picked, media: media, episode: episode, zip: zip, startSeconds: startSeconds, attempt: attempt)
        }

        if let (handle, file, title) = knownTorrent(for: media, episode: episode, zip: zip) {
            Log.playback.notice("Episode \(episode) from the torrent already chosen: \(title, privacy: .public)")
            // Prepared as the next episode's, it was in the session without being one of the user's.
            if TorrentLibrary.shared.entries[handle.infoHash] == nil {
                TorrentLibrary.shared.note(handle: handle, mediaId: media.id, title: title)
            }
            let source = try await torrents.playbackSource(for: handle, file: file, downloadOthers: downloadsOthers(handle),
                                                     startSeconds: startSeconds)
            BufferingStatus.watch(handle, file: file, episode: (media, episode))
            return source
        }

        let search: SourceSearch
        if nextKey == key, let made = keptSearch(mediaId: media.id, episode: episode) {
            Log.playback.notice("Episode \(episode) was searched for ahead: \(made.results.count) torrents")
            search = made
        } else {
            let count = sources().count
            Log.playback.notice("Searching \(count) sources for \(media.id) episode \(episode)")
            PlaybackManager.shared.preparationMessage = count == 1 ? "Searching for torrents…" : "Searching \(count) sources…"
            search = try await self.search(media: media, episode: episode, zip: zip)
            guard attempt.isCurrent else {
                // Its picker would open over what plays now.
                search.cancel()
                throw CancellationError()
            }
            keep(search, mediaId: media.id, episode: episode)
        }
        nextKey = nil
        guard search.best != nil else {
            throw SourceError.nothingFound(search.problems)
        }
        let picked = try await TorrentPickerPresenter.shared.pick(media: media, episode: episode, search: search,
                                                                  autoplay: BocchiSettings.sourcePreferences.autoSelect)
        guard attempt.isCurrent else {
            TorrentPreparer.shared.leave(picked)
            throw CancellationError()
        }
        return try await play(picked, media: media, episode: episode, zip: zip, startSeconds: startSeconds, attempt: attempt)
    }

    private func play(_ result: TorrentResult, media: ALMedia, episode: Int, zip: AniZipData?, startSeconds: Double,
                      attempt: BufferingStatus.Attempt) async throws -> PlaybackSource {
        TorrentPreparer.shared.take(result)
        let magnet = TorrentRanker.magnet(for: result, trackers: TrackerScraper.defaultTrackers)
        let hash = TorrentRanker.infoHash(of: result)
        Log.playback.notice("Opening \(result.title, privacy: .public)")
        // Before the wait for peers begins.
        try await torrents.askFirst?()
        PlaybackManager.shared.preparationMessage = "Finding peers…"
        let began = ContinuousClock.now
        leaveUnanswered(for: hash, attempt)
        // Picked once more, it gets another chance.
        gaveNothing.remove(hash)
        let watcher = Task { @MainActor [torrents] in
            // Peers turn up before the file list does.
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                // Once another was picked or something else plays, the wait for this one still takes a moment to end.
                guard !Task.isCancelled, attempt.isCurrent else { return }
                if ContinuousClock.now - began > BufferingStatus.patience { BufferingStatus.offerAnother((media, episode), insteadOf: hash) }
                if let handle = torrents.engine.torrent(infoHash: hash) {
                    let status = handle.status
                    PlaybackManager.shared.preparationMessage = "Getting the file list · \(status.peers) peer\(status.peers == 1 ? "" : "s")"
                }
            }
        }
        defer { watcher.cancel() }
        let handle = try await torrents.open(.magnet(magnet))
        if opening?.attempt == attempt { opening = nil }
        // The user went on to something else that plays from the same torrent: which of its files are wanted is
        // up to that. (Another torrent isn't removed here. It may have begun a file, which the Library would
        // take for a whole episode.)
        if !attempt.isCurrent, opening?.hash == hash || TorrentLibrary.shared.entries[hash] != nil { throw CancellationError() }
        let listTime = ContinuousClock.now - began
        Log.playback.notice("Got the file list of \(result.title, privacy: .public): \(handle.files.count) files")
        guard let file = mapFile(handle, media: media, episode: episode, zip: zip) else {
            // Prepared before it was chosen, it would stay with nothing to download.
            if handle.selectsNothing, TorrentLibrary.shared.entries[handle.infoHash] == nil {
                torrents.engine.remove(handle, deleteFiles: false)
            }
            throw SourceError.episodeNotInTorrent
        }
        remember(ChosenTorrent(hash: handle.infoHash, magnet: magnet, title: result.title, isBatch: result.isBatch), for: media.id)
        TorrentLibrary.shared.note(handle: handle, mediaId: media.id, title: result.title)
        let source = try await torrents.playbackSource(for: handle, file: file, downloadOthers: downloadsOthers(handle),
                                                 startSeconds: startSeconds)
        if attempt.isCurrent { BufferingStatus.watch(handle, file: file, listTime: listTime, episode: (media, episode)) }
        return source
    }

    /// The torrent whose file list playback waits for.
    private var opening: (hash: String, attempt: BufferingStatus.Attempt)?

    /// Removes the torrent waited for before when it never sent its file list: another was picked instead.
    /// One the library knows stays: it is to be kept on disk, or was there before.
    private func leaveUnanswered(for hash: String, _ attempt: BufferingStatus.Attempt) {
        if let old = opening?.hash, old != hash, TorrentLibrary.shared.entries[old] == nil,
           let handle = torrents.engine.torrent(infoHash: old), !handle.hasMetadata {
            torrents.engine.remove(handle, deleteFiles: false)
        }
        opening = (hash, attempt)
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

    /// How long a torrent may give nothing before another is offered.
    static let patience: Duration = .seconds(12)

    /// Shows "Try Another Torrent" until something else is being prepared: the picker with what the last
    /// search found, or a new search.
    /// - Parameter hash: The torrent that gives nothing.
    static func offerAnother(_ episode: (media: ALMedia, number: Int), insteadOf hash: String) {
        guard PlaybackManager.shared.preparationAction == nil else { return }
        Log.playback.notice("Nothing from the torrent for \(patience.components.seconds) s: offering another")
        PlayerEventLog.shared.add(.warning, "The torrent gave nothing for \(patience.components.seconds) s.")
        PlaybackManager.shared.preparationAction = .init(title: "Try Another Torrent") {
            TorrentPickerPresenter.shared.choose(media: episode.media, episode: episode.number, insteadOf: hash)
        }
    }

    /// One time that something is prepared to play. The same episode may be prepared twice in a row, from
    /// another torrent: its item doesn't tell the two apart.
    struct Attempt: Equatable {
        /// `PlaybackRequest.generation`. Nil when nobody plays it: it is never left then.
        let generation: Int?

        /// Nothing was started since, and the player is still open. An attempt nobody waits for any more must
        /// not open a picker or a torrent, nor show how far it is.
        @MainActor var isCurrent: Bool { generation == nil || generation == PlaybackManager.shared.openGeneration }
    }

    /// `attempt` prepares something to play: what is shown for the last torrent ends.
    static func begin(_ attempt: Attempt) {
        guard attempt.isCurrent else { return }
        task?.cancel()
        task = nil
        PlaybackManager.shared.preparationAction = nil
    }

    /// - Parameters:
    ///   - listTime: How long the file list took, when it had to be fetched.
    ///   - episode: What plays, to offer another torrent for.
    static func watch(_ handle: TorrentHandle, file: TorrentFile, listTime: Duration? = nil, episode: (media: ALMedia, number: Int)? = nil) {
        task?.cancel()
        guard file.progress < 1 else {
            PlaybackManager.shared.preparationMessage = nil
            return
        }
        let item = PlaybackManager.shared.currentItem?.id
        PlaybackManager.shared.preparationMessage = "Buffering…"
        let began = ContinuousClock.now
        var received = handle.status.totalDownloaded, lastReceived = began
        PlaybackManager.shared.preparationAction = nil
        task = Task { @MainActor in
            while !Task.isCancelled {
                let state = AetherPlayer.shared.playbackState
                guard PlaybackManager.shared.currentItem?.id == item, state == .loading || state == .idle else { break }
                let status = handle.status
                if status.totalDownloaded > received {
                    (received, lastReceived) = (status.totalDownloaded, .now)
                    PlaybackManager.shared.preparationAction = nil
                } else if let episode, ContinuousClock.now - lastReceived > patience {
                    offerAnother(episode, insteadOf: handle.infoHash)
                }
                let speed = ByteCountFormatter.string(fromByteCount: Int64(status.downloadRate), countStyle: .file)
                PlaybackManager.shared.preparationMessage = "Buffering · \(status.peers) peer\(status.peers == 1 ? "" : "s") · \(speed)/s"
                try? await Task.sleep(for: .milliseconds(500))
            }
            // Cancelled, the message is already another's.
            guard !Task.isCancelled, PlaybackManager.shared.currentItem?.id == item else { return }
            PlaybackManager.shared.preparationMessage = nil
            guard AetherPlayer.shared.playbackState == .playing else { return }
            let status = handle.status
            let wasted = status.totalDownloaded > 0 ? Double(status.totalWasted) / Double(status.totalDownloaded) : 0
            Log.playback.notice("""
                Stream started \(seconds(ContinuousClock.now - began), privacy: .public) after the file list\(listTime.map { " (which took \(seconds($0)))" } ?? "", privacy: .public): \
                \(status.peers) peers, \(status.totalDownloaded / 1_000_000) MB so far, \(wasted.formatted(.percent.precision(.fractionLength(0))), privacy: .public) of it for nothing
                """)
        }
    }

    private static func seconds(_ time: Duration) -> String {
        time.formatted(.units(allowed: [.seconds], width: .narrow, fractionalPart: .show(length: 1)))
    }
}
