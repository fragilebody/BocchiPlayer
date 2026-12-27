//
//  AnimeServer.swift
//  BocchiPlayer
//
//  BocchiPlayer's `MediaServer`: AniList says what there is to watch, and it or MyAnimeList remembers
//  what was watched; the video comes from BitTorrent (`SourceResolver`). KitaCore's player, detail page and
//  play queue only see this. Resume points stay on this Mac (`WatchHistory`).
//

import Foundation
import os
import KitaCore
import TorrentKit

nonisolated final class AnimeServer: MediaServer, MediaServerLateMarking, MediaServerKnownPages, @unchecked Sendable {
    var kind: ServerKind { lock.withLock { session?.kind } ?? .anilist }

    private let catalog: AnimeCatalog
    private let history: WatchHistory
    private let torrents: TorrentService
    /// The app's, unless a test brings its own.
    private let edits: ListEdits?
    private let makeMyAnimeList: @Sendable (ServerSession, String) -> MyAnimeListClient
    private let lock = NSLock()
    private var session: ServerSession?

    init(catalog: AnimeCatalog = .shared, history: WatchHistory = .shared, torrents: TorrentService = .shared,
         edits: ListEdits? = nil,
         myAnimeList: @escaping @Sendable (ServerSession, String) -> MyAnimeListClient = { AccountSignIn.myAnimeListClient(of: $0, token: $1) }) {
        self.catalog = catalog
        makeMyAnimeList = myAnimeList
        self.edits = edits
        self.history = history
        self.torrents = torrents
    }

    /// Signed in to nothing: browsing works, lists and progress stay on this Mac.
    static let guestSession = ServerSession(kind: .anilist, serverURL: BocchiConstants.AniList.site,
                                            userId: BocchiConstants.guestUserID, userName: "Guest")

    var isGuest: Bool { lock.withLock { session?.userId ?? BocchiConstants.guestUserID } == BocchiConstants.guestUserID }

    /// Whose list this server's changes are for. The catalog may be someone else's by the time one waiting is sent.
    private var account: String? { lock.withLock { session.map { ALViewer.account($0.kind, $0.userId) } } }

    private var language: TitleLanguage { BocchiSettings.titleLanguage }

    // MARK: - Authenticating

    func signIn(serverURL: URL, username: String, password: String) async throws -> (session: ServerSession, token: String) {
        // Accounts sign in through the browser (`AccountSignIn`), never with a password.
        throw AnimeServerError.passwordSignInUnsupported
    }

    func restore(session: ServerSession, token: String) {
        lock.withLock { self.session = session }
        let isGuest = session.userId == BocchiConstants.guestUserID
        // MyAnimeList's account is a guest at AniList, which is asked about the anime all the same.
        catalog.client.token = isGuest || session.kind != .anilist ? nil : token
        guard !isGuest, let id = Int(session.userId) else {
            catalog.useAniList()
            catalog.viewer = nil
            return
        }
        if session.kind == .myAnimeList {
            catalog.useMyAnimeList(makeMyAnimeList(session, token), accountId: id)
        } else {
            catalog.useAniList()
        }
        #if DEBUG
        // Its picture is known, and the user's own settings aren't adjusted to it.
        if let sample = SampleAccount.current {
            catalog.viewer = sample.viewer
            return
        }
        #endif
        catalog.restoreViewer(id: id, name: session.userName)
        // The avatar and preferences may have changed since.
        Task { [catalog, service = catalog.service] in
            if let viewer = try? await service.viewer(), viewer.id == id, catalog.service === service {
                catalog.viewer = viewer
                let needsRefresh = await MainActor.run { BocchiSettings.shared.syncScoreFormat(from: viewer) }
                if needsRefresh {
                    _ = try? await catalog.lists(policy: .refresh)
                    NotificationCenter.default.post(name: .animeChanged, object: nil)
                }
            }
        }
    }

    func signOut() {
        lock.withLock { session = nil }
        catalog.client.token = nil
        catalog.forgetAccount()
        catalog.useAniList()
        Task { @MainActor in BocchiSettings.shared.clearScoreFormat() }
    }

    func isReachable(timeout: TimeInterval) async -> Bool {
        var request = URLRequest(url: BocchiConstants.AniList.graphQL, timeoutInterval: timeout)
        request.httpMethod = "HEAD"
        do {
            _ = try await URLSession.shared.data(for: request)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Browsing

    /// The user's lists, as libraries.
    func libraries() async throws -> [MediaLibrary] {
        guard !isGuest else { return [] }
        return ALListStatus.allCases.map { MediaLibrary(id: "list:\($0.rawValue)", name: $0.label, kind: .shows) }
    }

    func items(_ query: ItemQuery, start: Int, limit: Int) async throws -> ItemPage {
        var media: [ALMedia]
        if let parent = query.parentId, parent.hasPrefix("list:"),
           let status = ALListStatus(rawValue: String(parent.dropFirst(5))) {
            media = try await catalog.lists()[status] ?? []
        } else {
            var search = ALSearch(search: query.searchTerm, sort: query.searchTerm == nil ? ["TRENDING_DESC"] : ["SEARCH_MATCH"])
            if !BocchiSettings.showAdult { search.isAdult = false }
            if query.favoritesOnly { search.onList = true }
            let page = start / max(limit, 1) + 1
            media = try await catalog.search(search, page: page, perPage: min(limit, 50)).media
            let items = media.map { AniListMapper.item($0, language: language, history: history.snapshot) }
            return ItemPage(items: items, totalCount: start + items.count + (items.count == limit ? limit : 0))
        }
        if query.kinds == [.movie] { media = media.filter(\.isMovie) }
        let all = media.map { AniListMapper.item($0, language: language, history: history.snapshot) }
        let page = Array(all.dropFirst(start).prefix(limit))
        return ItemPage(items: page, totalCount: all.count)
    }

    /// Episodes left partway here, newest first: whatever their page offers to resume, also when the episode
    /// or the whole show is marked watched.
    func continueWatching(limit: Int) async throws -> [MediaItem] {
        var candidates: [(ALMedia, Int)] = []
        for (id, _) in history.inProgress(limit: limit * 2) {
            guard let parsed = AnimeID(id), let episode = parsed.episode else { continue }
            guard let media = await knownMedia(parsed.mediaId) else { continue }
            candidates.append((media, episode))
        }
        return Array(await episodeItems(candidates).compactMap { $0 }.prefix(limit))
    }

    /// The next episode of each show being watched: from the user's list when signed in, else from
    /// what was watched here.
    func nextUp(limit: Int) async throws -> [MediaItem] {
        var candidates: [(ALMedia, Int)] = []
        if !isGuest {
            let lists = try await catalog.lists()
            for media in (lists[.current] ?? []) + (lists[.repeating] ?? []) {
                let next = (media.mediaListEntry?.progress ?? 0) + 1
                if next <= media.playableEpisodeCount { candidates.append((media, next)) }
            }
        } else {
            for recent in history.recentAnime(limit: limit * 2) {
                guard let media = await knownMedia(recent.mediaId), let episode = AnimeID(recent.episodeId)?.episode else { continue }
                let next = recent.entry.isPlayed ? episode + 1 : episode
                if next <= media.playableEpisodeCount { candidates.append((media, next)) }
            }
        }
        return await episodeItems(Array(candidates.prefix(limit))).compactMap { $0 }
    }

    /// The episodes as their show's page has them: with TMDB's (else ani.zip's) picture and title for
    /// each, where they have them, rather than the show's banner and "Episode 9". In order; nil where
    /// an episode isn't out.
    ///
    /// What is kept comes at once when it has the episode. An episode that came out since its show's
    /// data was kept waits a little for ani.zip and TMDB; when they take longer, the row shows it
    /// generic and `episodeDataChanged` is posted once they have answered, so Home asks again.
    private func episodeItems(_ episodes: [(ALMedia, Int)]) async -> [MediaItem?] {
        let snapshot = history.snapshot
        let language = language
        let aniZip = catalog.aniZip
        return await withTaskGroup(of: (Int, MediaItem?).self) { group in
            for (index, (media, number)) in episodes.enumerated() {
                group.addTask {
                    let build: @Sendable (AniZipData?, TMDBDetails?) -> MediaItem? = { zip, tmdb in
                        AniListMapper.episodes(media, zip: zip, tmdb: tmdb, language: language, history: snapshot)
                            .first { $0.episodeNumber == number }
                    }
                    let kept = aniZip.kept(anilistId: media.id)
                    // Detached, so a fetch the row stops waiting for still finishes and is kept.
                    let zipWork = Task.detached(priority: .userInitiated) {
                        await aniZip.data(anilistId: media.id, malId: media.idMal, needing: number)
                    }
                    let tmdbWork = Task.detached(priority: .userInitiated) {
                        await TMDBMetadata.details(for: media, mappings: kept?.mappings, needing: number)
                    }
                    async let tmdbAnswer = withTimeLimit(BocchiConstants.TMDB.wait) { await tmdbWork.value }
                    // A kept copy with the episode is used at once (`zipWork` refreshes it when old).
                    let zipAnswer: AniZipData?? = kept?.episode(number)?.bestTitle != nil
                        ? .some(kept)
                        : await withTimeLimit(BocchiConstants.Cache.homeEpisodeDataWait) { await zipWork.value }
                    let tmdb = await tmdbAnswer
                    let item = build(zipAnswer ?? kept, tmdb ?? nil)
                    if let item, zipAnswer == nil || tmdb == nil {
                        Task.detached(priority: .utility) {
                            let late = build(await zipWork.value ?? kept, await tmdbWork.value)
                            guard let late, late.title != item.title || late.artwork[.thumb] != item.artwork[.thumb] else { return }
                            await MainActor.run { NotificationCenter.default.post(name: .episodeDataChanged, object: media.id) }
                        }
                    }
                    return (index, item)
                }
            }
            var items = [MediaItem?](repeating: nil, count: episodes.count)
            for await (index, item) in group { items[index] = item }
            return items
        }
    }

    /// What is airing now, most talked about first.
    func latest(limit: Int) async throws -> [MediaItem] {
        var search = ALSearch(sort: ["TRENDING_DESC"], statuses: ["RELEASING"])
        if !BocchiSettings.showAdult { search.isAdult = false }
        return try await catalog.search(search, perPage: min(limit, 50)).media
            .map { AniListMapper.item($0, language: language, history: history.snapshot) }
    }

    /// AniList has no seasons: each season is an entry of its own, linked as sequel and prequel.
    func seasons(seriesId: String) async throws -> [MediaItem] { [] }

    @concurrent func episodes(seriesId: String, seasonId: String?) async throws -> [MediaItem] {
        guard let id = AnimeID(seriesId)?.mediaId else { throw AnimeServerError.notFound }
        let media = try await catalog.media(id)
        // The newest episode out: ani.zip and TMDB are asked again sooner while they have nothing for it.
        let latest = media.playableEpisodeCount > 0 ? media.playableEpisodeCount : nil
        async let zip = catalog.aniZip.data(anilistId: media.id, malId: media.idMal, needing: latest,
                                            waitingAtMost: BocchiConstants.Cache.homeEpisodeDataWait)
        async let tmdb = TMDBMetadata.details(for: media, mappings: catalog.aniZip.kept(anilistId: media.id)?.mappings,
                                              needing: latest, waitingAtMost: BocchiConstants.TMDB.wait)
        return AniListMapper.episodes(media, zip: await zip, tmdb: await tmdb, language: language, history: history.snapshot)
    }

    @concurrent func item(id: String) async throws -> MediaItem {
        if let direct = DirectTorrentID(id) { return direct.item }
        if let file = LocalFileID(id) { return file.item }
        guard let parsed = AnimeID(id) else { throw AnimeServerError.notFound }
        switch parsed {
        case .media(let mediaId):
            let media = try await catalog.media(mediaId)
            // ani.zip's TV ids, for skip segments, from the copy kept when the episodes were listed
            // (playing always lists them first); an anime page doesn't wait for ani.zip.
            let mappings = catalog.aniZip.kept(anilistId: media.id)?.mappings
            let tmdb = await TMDBMetadata.details(for: media, mappings: mappings, waitingAtMost: BocchiConstants.TMDB.wait)
            return AniListMapper.item(media, language: language, history: history.snapshot, mappings: mappings, tmdb: tmdb)
        case .episode:
            let episodes = try await episodes(seriesId: AnimeID.media(parsed.mediaId).string, seasonId: nil)
            guard let episode = episodes.first(where: { $0.id == id }) else { throw AnimeServerError.notFound }
            return episode
        }
    }

    /// AniList knows nothing of files.
    var hasFileDetails: Bool { false }

    /// An anime's page from what Home, the lists and `PagePreloader` have fetched, as `item(id:)` and
    /// `episodes(seriesId:seasonId:)` would answer. Without TMDB's or ani.zip's part it has no pictures: the
    /// ones AniList has would only be replaced a moment later.
    func knownPage(id: String) -> KnownPage? {
        guard case .media(let mediaId) = AnimeID(id), let media = catalog.inMemory(mediaId) else { return nil }
        let aniZip = catalog.aniZip.inMemory(anilistId: mediaId)
        let zip = aniZip ?? nil
        let tmdb = TMDBMetadata.inMemory(mediaId)
        let isComplete = (tmdb != nil || !TMDBClient.shared.isEnabled) && (aniZip != nil || media.playableEpisodeCount == 0)
        let snapshot = history.snapshot
        var item = AniListMapper.item(media, language: language, history: snapshot, mappings: zip?.mappings, tmdb: tmdb ?? nil)
        var episodes = media.isMovie ? [] : AniListMapper.episodes(media, zip: zip, tmdb: tmdb ?? nil, language: language, history: snapshot)
        if !isComplete {
            item.artwork[.backdrop] = nil
            item.artwork[.thumb] = nil
            for index in episodes.indices { episodes[index].artwork = [:] }
        }
        return KnownPage(item: item, episodes: episodes, isComplete: isComplete)
    }

    /// View ▸ Refresh on an anime's page: ani.zip's and TMDB's data too, for as long as a page waits.
    @concurrent static func renewDetails(of media: ALMedia, catalog: AnimeCatalog = .shared) async {
        async let zip = catalog.aniZip.data(anilistId: media.id, malId: media.idMal, policy: .refresh,
                                            waitingAtMost: BocchiConstants.Cache.preloadWait)
        async let tmdb = TMDBMetadata.details(for: media, mappings: catalog.aniZip.kept(anilistId: media.id)?.mappings,
                                              policy: .refresh, waitingAtMost: BocchiConstants.Cache.preloadWait)
        _ = await (zip, tmdb)
    }

    func setPlayed(_ played: Bool, itemId: String) async throws {
        try await setPlayed(played, itemId: itemId, waitingSince: nil)
    }

    /// Watched episodes move the entry on the user's list forward (never back, unless marked unwatched).
    /// - Parameter waitingSince: When it was marked, if it couldn't be sent then. A list change made
    ///   since wins over a waiting "unwatched".
    func setPlayed(_ played: Bool, itemId: String, waitingSince: Date?) async throws {
        guard let parsed = AnimeID(itemId) else { return }
        // The film's own mark is kept under its one episode.
        var historyId: String? = itemId
        if case .media = parsed {
            let isMovie = await knownMedia(parsed.mediaId)?.isMovie ?? false
            historyId = isMovie ? AnimeID.episode(parsed.mediaId, 1).string : nil
        }
        if played {
            if let historyId {
                // Not as of now: a mark still waiting after this would pass for older than the history, and be dropped.
                history.setPlayed(true, historyId, at: waitingSince ?? Date())
            } else {
                // The whole show: none of its episodes is left partway.
                history.entries(of: parsed.mediaId).keys.forEach(history.clearPosition)
            }
            if parsed.episode != nil { Task { @MainActor in ReleaseWatcher.shared.watched(itemId) } }
        }
        guard !isGuest else {
            if !played, let historyId { history.setPlayed(false, historyId) }
            return
        }
        let edits = await listEdits()
        let mark = await edits.mark(itemId)
        let language = language, kind = kind
        do {
            let edit = try await catalog.edit(parsed.mediaId, by: played ? .watching : .user, for: account) { media in
                let change: AniListClient.EntryChange?
                if played {
                    change = parsed.episode.map { ListProgress.afterWatching(episode: $0, of: media) }
                        ?? ListProgress.afterWatchingAll(of: media)
                } else {
                    try Self.checkUnwatching(parsed.episode, of: media, title: media.title.display(language),
                                             on: kind, mark: mark, waitingSince: waitingSince)
                    change = parsed.episode.map { ListProgress.afterUnwatching(episode: $0, of: media) }
                        ?? ListProgress.afterUnwatchingAll(of: media)
                }
                return change.map { .change($0) } ?? .nothing
            }
            if !played, let historyId { history.setPlayed(false, historyId) }
            if let mark, let edit { await edits.marked(itemId, mark, edit) }
        } catch let refusal as ListChangeRefused {
            // It can't be on the user's list at all: remembered here alone, like a guest's.
            if refusal == .notOnMyAnimeList { await markHere(played, parsed, historyId: historyId) }
            if mark != nil, refusal == .changedElsewhere || refusal == .notOnMyAnimeList { await edits.refused(itemId, refusal) }
            throw refusal
        } catch {
            // It waits to be sent; this Mac's own record needn't.
            if !played, let historyId { history.setPlayed(false, historyId) }
            throw error
        }
    }

    /// Marks an episode, a film or every episode of a show on this device alone.
    private func markHere(_ played: Bool, _ id: AnimeID, historyId: String?) async {
        if let historyId { return history.setPlayed(played, historyId) }
        guard played else { return history.entries(of: id.mediaId).keys.forEach { history.setPlayed(false, $0) } }
        let count = await knownMedia(id.mediaId)?.playableEpisodeCount ?? 0
        for episode in 0..<count { history.setPlayed(true, AnimeID.episode(id.mediaId, episode + 1).string) }
    }

    /// Refuses an "unwatched" that would do something else than the user agreed to.
    private static func checkUnwatching(_ episode: Int?, of media: ALMedia, title: String, on service: ServerKind,
                                        mark: ListEdits.Mark?, waitingSince: Date?) throws {
        if let waitingSince, let changed = media.mediaListEntry?.updatedAt,
           TimeInterval(changed) > waitingSince.timeIntervalSince1970 + 2 {
            throw ListChangeRefused.superseded
        }
        if let mark, let warning = ListProgress.unwatchWarning(episode: episode, of: media, title: title, on: service),
           warning != mark.warning {
            throw ListChangeRefused.changedElsewhere
        }
    }

    private func listEdits() async -> ListEdits {
        if let edits { return edits }
        return await MainActor.run { ListEdits.shared }
    }

    func setFavorite(_ favorite: Bool, itemId: String) async throws {
        guard !isGuest, let parsed = AnimeID(itemId) else { return }
        try await catalog.setFavourite(favorite, mediaId: parsed.mediaId)
    }

    /// From memory or disk, else AniList.
    private func knownMedia(_ id: Int) async -> ALMedia? {
        if let cached = catalog.cached(id) { return cached }
        return try? await catalog.media(id)
    }

    // MARK: - Artwork

    func artworkURL(for item: MediaItem, kind: ArtworkKind, pixelWidth: Int) -> URL? {
        Self.artworkToken(for: item, kind: kind).flatMap { Self.imageURL($0, pixelWidth: pixelWidth) }
    }

    private static func artworkToken(for item: MediaItem, kind: ArtworkKind) -> String? {
        switch kind {
        case .logo: item.artwork[.logo]
        case .thumb: item.artwork[.thumb] ?? item.artwork[.backdrop] ?? item.artwork[.poster]
        case .backdrop: item.artwork[.backdrop] ?? item.artwork[.thumb]
        case .poster: item.artwork[.poster]
        }
    }

    /// An episode without a picture of its own shows its anime's artwork: kept once for the anime, not
    /// once for each episode.
    func artworkSource(for item: MediaItem, kind: ArtworkKind) -> ArtworkSource {
        guard let token = Self.artworkToken(for: item, kind: kind) else { return ArtworkSource(ownerId: item.id, kind: kind, tag: nil) }
        let anime = item.kind == .episode ? item.seriesId ?? item.id : item.id
        for shared in [ArtworkKind.backdrop, .poster] where item.artwork[shared] == token {
            return ArtworkSource(ownerId: anime, kind: shared, tag: token)
        }
        return ArtworkSource(ownerId: item.id, kind: kind, tag: token)
    }

    func personImageURL(for person: MediaPerson, pixelWidth: Int) -> URL? {
        person.imageToken.flatMap { Self.imageURL($0, pixelWidth: pixelWidth) }
    }

    /// AniList's and ani.zip's pictures are URLs; TMDB's are "tmdb:" tokens sized when asked for.
    private static func imageURL(_ token: String, pixelWidth: Int) -> URL? {
        TMDBImage.url(token: token, pixelWidth: pixelWidth) ?? URL(string: token)
    }

    func userAvatarURL(pixelWidth: Int) -> URL? {
        (catalog.viewer?.avatar?.large ?? catalog.viewer?.avatar?.medium).flatMap(URL.init(string:))
    }

    func trickplaySheetRequest(for item: MediaItem, manifest: TrickplayManifest, sheet: Int) -> URLRequest? { nil }

    // MARK: - Playback

    func playbackSource(for item: MediaItem, request: PlaybackRequest) async throws -> PlaybackSource {
        torrents.openedHash = nil
        if let file = LocalFileID(item.id) { return file.source }
        if let direct = DirectTorrentID(item.id) {
            let handle = try await torrents.open(direct.source)
            let videos = TorrentService.videoFiles(in: handle.files)
            let file = direct.fileIndex.flatMap { index in handle.files.first { $0.index == index } } ?? videos.first
            guard let file else { throw AnimeServerError.noVideoInTorrent }
            // A torrent kept on disk goes on downloading its other files while one plays.
            let kept = await MainActor.run { TorrentLibrary.shared.isKept(handle.infoHash) }
            return try await torrents.playbackSource(for: handle, file: file, downloadOthers: kept, startSeconds: request.startPositionSeconds)
        }
        guard let parsed = AnimeID(item.id) else { throw AnimeServerError.notFound }
        let media = try await catalog.media(parsed.mediaId)
        let episode = parsed.episode ?? 1
        if await StreamResolver.wantsStream(mediaId: media.id, episode: episode) {
            return try await StreamResolver.resolve(media: media, episode: episode, request: request)
        }
        return try await SourceResolver.resolve(media: media, episode: episode, request: request)
    }

    func reportStart(_ report: PlaybackReport) async {}

    func reportProgress(_ report: PlaybackReport) async {
        await record(report, saveWithin: BocchiConstants.Playback.historySaveInterval)
    }

    func reportStopped(_ report: PlaybackReport) async throws {
        await record(report, saveWithin: 0)
    }

    /// The stop report only keeps the resume point here: the list's progress moves on through `setPlayed`.
    var marksPlayedFromStopReport: Bool { false }

    /// AniList has none; they are in `WatchHistory`.
    var keepsResumePoints: Bool { true }

    /// Keeps the resume point. A movie's is kept under its one episode.
    private func record(_ report: PlaybackReport, saveWithin: TimeInterval) async {
        guard let parsed = AnimeID(report.itemId) else { return }
        let id = parsed.episode == nil ? AnimeID.episode(parsed.mediaId, 1).string : parsed.string
        // Stopped at the start, or the resume point cleared: the player may be playing something else.
        guard report.positionSeconds > 0 else { return history.clearPosition(id) }
        let duration = await MainActor.run { AetherPlayer.shared.duration }
        history.record(id, position: report.positionSeconds, duration: duration, saveWithin: saveWithin)
    }

    // MARK: - Downloading

    func downloadPlan(for item: MediaItem, quality: DownloadQuality, audioLanguage: String?) async throws -> DownloadPlan {
        // Torrents are kept on disk by the torrent manager, not as HTTP downloads.
        throw DownloadError.notDownloadable
    }

    func cancelTranscode(sessionId: String) async {}
}

nonisolated enum AnimeServerError: LocalizedError, Equatable {
    case passwordSignInUnsupported
    case notFound
    case noVideoInTorrent

    var errorDescription: String? {
        switch self {
        case .passwordSignInUnsupported: return "Sign in in the browser."
        case .notFound: return "That anime could not be found."
        case .noVideoInTorrent: return "The torrent has no video file."
        }
    }
}

/// A video on disk played by itself, not as an anime's episode: `file|<path>`. Nothing about it is
/// kept, on AniList or here.
nonisolated struct LocalFileID: Equatable {
    var path: String

    init(path: String) { self.path = path }

    init?(_ id: String) {
        guard id.hasPrefix("file|") else { return nil }
        path = String(id.dropFirst(5))
    }

    var id: String { "file|" + path }
    var item: MediaItem { MediaItem(id: id, title: (path as NSString).lastPathComponent, kind: .movie) }
    var source: PlaybackSource { PlaybackSource(url: URL(fileURLWithPath: path), method: .directPlay, sourceId: id) }
}

/// A torrent opened directly (a magnet link, a .torrent file), not through an anime's page:
/// `bt|<file index>|<magnet>`.
nonisolated struct DirectTorrentID: Equatable {
    var magnet: String
    var fileIndex: Int?
    var title: String

    init(magnet: String, fileIndex: Int? = nil, title: String? = nil) {
        self.magnet = magnet
        self.fileIndex = fileIndex
        self.title = title ?? Self.displayName(ofMagnet: magnet) ?? "Torrent"
    }

    init?(_ id: String) {
        let parts = id.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0] == "bt" else { return nil }
        self.init(magnet: parts[2], fileIndex: Int(parts[1]))
    }

    var id: String { "bt|\(fileIndex.map(String.init) ?? "")|\(magnet)" }

    var source: TorrentSource { .magnet(magnet) }

    var item: MediaItem {
        MediaItem(id: id, title: title, kind: .movie)
    }

    /// The magnet's `dn` (display name).
    static func displayName(ofMagnet magnet: String) -> String? {
        // A space may be written as a plus sign.
        URLComponents(string: magnet.replacingOccurrences(of: "+", with: "%20"))?.queryItems?.first { $0.name == "dn" }?.value
    }
}

extension AppState {
    /// Whether the account in use is the guest. Not the saved session: while a saved account's
    /// token can't be read, a guest stands in for the launch and the saved account is kept.
    var isBrowsingAsGuest: Bool { Self.isGuest(server) }

    /// The server is usually KitaCore's offline layer around the `AnimeServer`; look through it.
    nonisolated static func isGuest(_ server: (any MediaServer)?) -> Bool {
        let base = (server as? CachingMediaServer)?.base ?? server
        return (base as? AnimeServer)?.isGuest ?? true
    }
}
