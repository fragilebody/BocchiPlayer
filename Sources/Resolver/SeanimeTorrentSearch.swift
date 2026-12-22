//
//  SeanimeTorrentSearch.swift
//  BocchiPlayer
//
//  A Seanime anime-torrent provider as a `TorrentSearchSource`, asked the way Seanime asks it
//  (seanime/internal/torrents/torrent/search.go): `smartSearch` with the episode, resolution and
//  AniDB ids when the provider can, else `search` with the anime's title. Its `AnimeTorrent`s become
//  `TorrentResult`s; other episodes are dropped (a plain `search` lists a whole show), and results
//  without an info hash or magnet are completed with `getTorrentMagnetLink` / `getTorrentInfoHash`.
//

import Foundation
import Anitomy
import os
import KitaCore

/// The anime, as Seanime describes it to torrent providers (hibiketorrent.Media).
nonisolated struct TorrentSearchMedia: Encodable, Equatable, Sendable {
    struct FuzzyDate: Encodable, Equatable, Sendable {
        var year: Int
        var month: Int?
        var day: Int?
    }

    var id: Int
    var idMal: Int?
    var status: String
    var format: String
    var englishTitle: String?
    var romajiTitle: String
    var episodeCount: Int
    var absoluteSeasonOffset: Int
    var synonyms: [String]
    var isAdult: Bool
    var startDate: FuzzyDate?

    init(media m: ALMedia, absoluteSeasonOffset: Int) {
        id = m.id
        idMal = m.idMal
        status = m.status ?? "NOT_YET_RELEASED"
        format = m.format ?? "TV"
        englishTitle = m.title.english
        romajiTitle = m.title.romaji ?? m.title.userPreferred ?? m.title.english ?? ""
        episodeCount = m.episodes ?? -1
        self.absoluteSeasonOffset = absoluteSeasonOffset
        synonyms = m.synonyms ?? []
        isAdult = m.isAdult ?? false
        startDate = m.startDate?.year.map { FuzzyDate(year: $0, month: m.startDate?.month, day: m.startDate?.day) }
    }
}

/// `smartSearch(opts)`'s argument (hibiketorrent.AnimeSmartSearchOptions).
nonisolated struct TorrentSmartSearchOptions: Encodable, Equatable, Sendable {
    var media: TorrentSearchMedia
    var query: String
    var batch: Bool
    var episodeNumber: Int
    var resolution: String
    var anidbAID: Int
    var anidbEID: Int
    var bestReleases: Bool
}

/// `search(opts)`'s argument (hibiketorrent.AnimeSearchOptions).
nonisolated struct TorrentSimpleSearchOptions: Encodable, Equatable, Sendable {
    var media: TorrentSearchMedia
    var query: String
}

/// What to ask a provider, and how to read its answers. Pure, so it's tested without a provider.
nonisolated enum SeanimeTorrentSearch {
    /// How many results without a hash are looked up, and how many lookups run at once.
    static let hashLookupLimit = 20
    static let hashLookupsAtOnce = 4

    /// AniDB's (or TVDB's) number of the episode counted from the show's first season, minus
    /// AniList's: how far this season's numbering is shifted. 0 when unknown.
    static func absoluteOffset(_ request: TorrentSearchRequest) -> Int {
        guard let absolute = request.query.absoluteEpisode, absolute > request.episode else { return 0 }
        return absolute - request.episode
    }

    static func media(_ request: TorrentSearchRequest) -> TorrentSearchMedia {
        TorrentSearchMedia(media: request.media, absoluteSeasonOffset: absoluteOffset(request))
    }

    /// The smart searches to run: the episode, and a batch when the show is out and the provider
    /// takes batches. A filter the provider doesn't list is left at its zero value, as Seanime does.
    static func smartSearches(_ request: TorrentSearchRequest, settings: TorrentProviderSettings) -> [TorrentSmartSearchOptions] {
        let episode = request.isMovie ? 1 : request.episode
        let single = TorrentSmartSearchOptions(
            media: media(request),
            query: "",
            batch: false,
            episodeNumber: settings.supports("episodeNumber") ? episode : 0,
            resolution: settings.supports("resolution") ? request.preferences.resolution : "",
            anidbAID: request.query.anidbAid ?? 0,
            anidbEID: request.query.anidbEid ?? 0,
            bestReleases: false)
        var searches = [single]
        if request.wantsBatch, settings.supports("batch") {
            var batch = single
            batch.batch = true
            batch.episodeNumber = 0
            searches.append(batch)
        }
        return searches
    }

    /// For a provider that can't smart search: the anime's title, as Seanime cleans it.
    static func simpleSearch(_ request: TorrentSearchRequest) -> TorrentSimpleSearchOptions {
        let media = media(request)
        return TorrentSimpleSearchOptions(media: media, query: cleanTitle(media.romajiTitle))
    }

    /// Seanime's `CleanMediaTitle`: no season words, no bracketed parts, single spaces.
    static func cleanTitle(_ title: String) -> String {
        var out = title.replacing(#/\([^)]*\)|\[[^\]]*\]/#, with: " ")
        out = out.replacing(#/(?i)\b(season|cour|part)\s*\d+\b|\b\d+(st|nd|rd|th)\s+season\b/#, with: " ")
        out = out.replacing(#/[:!?~]/#, with: " ")
        return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The episodes a name says it has (Anitomy), whole numbers only.
    static func parsedEpisodes(_ name: String) -> [Int] {
        Anitomy.parse(name).episodes.compactMap { Double($0) }.compactMap { Int(exactly: $0) }
    }

    /// The season a title names: "Season 2", "2nd Season", "S2", "Show II", "Show 2".
    static func seasonNamed(in title: String) -> Int? {
        if let m = title.firstMatch(of: #/(?i)\bseason\s*(\d{1,2})\b/#) { return Int(m.1) }
        if let m = title.firstMatch(of: #/(?i)\b(\d{1,2})(?:st|nd|rd|th)\s+season\b/#) { return Int(m.1) }
        if let m = title.firstMatch(of: #/(?i)\b(second|third|fourth|fifth)\s+season\b/#) {
            return ["second": 2, "third": 3, "fourth": 4, "fifth": 5][m.1.lowercased()]
        }
        if let m = title.firstMatch(of: #/\bS(\d{1,2})\b/#) { return Int(m.1) }
        if let m = title.firstMatch(of: #/\s(II|III|IV)\s*$/#) { return ["II": 2, "III": 3, "IV": 4][String(m.1)] }
        if let m = title.firstMatch(of: #/\s([2-9])\s*$/#) { return Int(m.1) }
        return nil
    }

    /// The season numbers a release of this anime may carry: TVDB's, and those its titles name (they
    /// can differ). Empty when unknown.
    static func seasons(_ request: TorrentSearchRequest) -> Set<Int> {
        let titles = request.media.title.all + (request.media.synonyms ?? [])
        return Set(titles.compactMap(seasonNamed) + [request.query.season].compactMap { $0 })
    }

    /// Whether `torrent` is the episode asked for, or a batch that may hold it: the provider's
    /// `episodeNumber` when it gives one, else the name, as Seanime reads results. Unlike Seanime, the
    /// season counts too, since a plain search lists every season of a show.
    static func matches(_ torrent: AnimeTorrent, _ request: TorrentSearchRequest) -> Bool {
        if request.isMovie || torrent.isBatch { return true }
        if torrent.isBetweenEpisodes { return false }
        let parsed = Anitomy.parse(torrent.name)
        let number: Int
        if torrent.episodeNumber >= 0 {
            number = torrent.episodeNumber
        } else {
            let named = parsed.episodes.compactMap { Double($0) }
            // No number, or several (a range): Seanime takes it for a batch.
            guard named.count == 1 else { return true }
            // "12.5" is a recap or a special.
            guard let whole = Int(exactly: named[0]) else { return false }
            number = whole
        }
        let isAbsolute = number == request.query.absoluteEpisode && number != request.episode
        guard number == request.episode || isAbsolute else { return false }
        let seasons = seasons(request)
        if let season = parsed.season ?? parsed.title.flatMap(seasonNamed) {
            // Numbered from the show's start, a release may call it all season 1.
            return seasons.isEmpty || seasons.contains(season) || (isAbsolute && season == 1)
        }
        // "Show - 01" is season 1's, when this anime's own titles say "Season 2".
        let isLaterSeason = request.media.title.all.contains { (seasonNamed(in: $0) ?? 1) > 1 }
        return isAbsolute || torrent.confirmed || !isLaterSeason
    }

    /// Whether Seanime would read `torrent` as a batch: it says so, or its name gives no single episode.
    static func isBatch(_ torrent: AnimeTorrent, _ request: TorrentSearchRequest) -> Bool {
        if torrent.isBatch { return true }
        guard !request.isMovie, torrent.episodeNumber < 0 else { return false }
        return parsedEpisodes(torrent.name).count != 1
    }

    static func result(_ torrent: AnimeTorrent, sourceId: String, request: TorrentSearchRequest) -> TorrentResult {
        let magnet = torrent.magnetLink.hasPrefix("magnet:") ? torrent.magnetLink : ""
        let hash = torrent.infoHash.isEmpty ? (TorrentRanker.infoHash(fromMagnet: magnet) ?? "") : torrent.infoHash
        let type: String? = isBatch(torrent, request) ? "batch" : torrent.isBestRelease ? "best" : nil
        var result = TorrentResult(title: torrent.name, link: magnet.isEmpty ? torrent.link : magnet, hash: hash,
                             seeders: torrent.seeders, leechers: torrent.leechers, downloads: torrent.downloadCount,
                             size: torrent.size, date: torrent.date.isEmpty ? nil : ISO8601DateFormatter.flexible(torrent.date),
                             accuracy: torrent.confirmed ? "high" : "medium", type: type, sourceId: sourceId)
        result.isBestBatch = result.isBatch && torrent.isBestRelease
        return result
    }

    /// Whether a result still needs its hash looked up.
    static func needsHash(_ torrent: AnimeTorrent) -> Bool {
        torrent.infoHash.isEmpty && TorrentRanker.infoHash(fromMagnet: torrent.magnetLink) == nil
    }
}

/// A Seanime anime-torrent provider, run by `SeanimeRuntime`.
struct SeanimeTorrentSource: TorrentSearchSource {
    let provider: InstalledStreamProvider

    nonisolated static let idPrefix = "seanime:"

    nonisolated static func providerID(from sourceId: String) -> String? {
        sourceId.hasPrefix(idPrefix) ? String(sourceId.dropFirst(idPrefix.count)) : nil
    }

    var id: String { Self.idPrefix + provider.id }
    var name: String { provider.manifest.name }

    func search(_ request: TorrentSearchRequest, found: @escaping ([TorrentResult]) async -> Void) async throws {
        let runtime = SeanimeRuntime.shared
        let settings = try await runtime.torrentSettings(for: provider)
        guard settings.canSmartSearch else {
            await handOver(try await runtime.torrentSearch(provider, SeanimeTorrentSearch.simpleSearch(request)), request, found)
            return
        }
        // Started together, awaited in turn (see `SourceSearch` on task groups).
        let tasks = SeanimeTorrentSearch.smartSearches(request, settings: settings).map { options in
            Task { @MainActor in
                let torrents = try await runtime.torrentSmartSearch(provider, options)
                await handOver(torrents, request, found)
                return !torrents.isEmpty
            }
        }
        var foundAny = false
        var failure: Error?
        for (index, task) in tasks.enumerated() {
            do {
                if try await task.value { foundAny = true }
            } catch {
                // The episode's search failing is a failure; a batch search's isn't, if the episode's worked.
                if index == 0 { failure = error }
            }
        }
        if let failure, !foundAny { throw failure }
    }

    /// Hands over those of `torrents` that have the episode: first the ones that can be played as they are, then
    /// those that came without a hash, as their magnet (else info hash) is looked up. That is done a few at a time
    /// and for at most `hashLookupLimit` of them; the rest can't be played and are left out.
    private func handOver(_ torrents: [AnimeTorrent], _ request: TorrentSearchRequest, _ found: ([TorrentResult]) async -> Void) async {
        let kept = torrents.filter { SeanimeTorrentSearch.matches($0, request) }
        Log.playback.notice("\(self.name, privacy: .public): \(torrents.count) torrents, \(kept.count) for episode \(request.episode)")
        func results(_ torrents: [AnimeTorrent]) -> [TorrentResult] {
            torrents.map { SeanimeTorrentSearch.result($0, sourceId: id, request: request) }
        }
        await found(results(kept.filter { !SeanimeTorrentSearch.needsHash($0) }))
        let missing = Array(kept.filter(SeanimeTorrentSearch.needsHash).prefix(SeanimeTorrentSearch.hashLookupLimit))
        let runtime = SeanimeRuntime.shared
        let clock = ContinuousClock()
        let end = clock.now + TorrentSourceTimeout.hashLookups
        var start = 0
        while start < missing.count, clock.now < end {
            let tasks = missing[start..<min(start + SeanimeTorrentSearch.hashLookupsAtOnce, missing.count)].map { torrent in
                Task { @MainActor () -> AnimeTorrent in
                    var torrent = torrent
                    let magnet = (try? await runtime.torrentMagnetLink(provider, torrent)) ?? ""
                    if TorrentRanker.infoHash(fromMagnet: magnet) != nil {
                        torrent.magnetLink = magnet
                    } else {
                        torrent.infoHash = ((try? await runtime.torrentInfoHash(provider, torrent)) ?? "").lowercased()
                    }
                    return torrent
                }
            }
            var completed: [AnimeTorrent] = []
            for task in tasks { completed.append(await task.value) }
            await found(results(completed.filter { !SeanimeTorrentSearch.needsHash($0) }))
            start += SeanimeTorrentSearch.hashLookupsAtOnce
        }
    }
}
