//
//  AniListMapper.swift
//  BocchiPlayer
//
//  AniList entries as KitaCore's `MediaItem`s. An entry is a series (or a movie); its episodes are
//  made up from the episode count, AniList's airing schedule and ani.zip's episode data.
//
//  Ids: `al:<anilist id>` for an entry, `al:<anilist id>:<episode>` for one of its episodes.
//

import Foundation
import KitaCore

nonisolated enum TitleLanguage: String, Codable, CaseIterable, Sendable {
    case romaji, english, native

    var label: String {
        switch self {
        case .romaji: return "Romaji"
        case .english: return "English"
        case .native: return "Native"
        }
    }
}

nonisolated extension ALTitle {
    func display(_ language: TitleLanguage) -> String {
        let preferred: String?
        switch language {
        case .romaji: preferred = romaji
        case .english: preferred = english
        case .native: preferred = native
        }
        return preferred ?? userPreferred ?? romaji ?? english ?? native ?? "Untitled"
    }
}

nonisolated enum AnimeID: Equatable, Hashable, Sendable {
    case media(Int)
    case episode(Int, Int)

    init?(_ id: String) {
        let parts = id.split(separator: ":")
        guard parts.first == "al", parts.count >= 2, let media = Int(parts[1]) else { return nil }
        if parts.count == 3, let episode = Int(parts[2]) {
            self = .episode(media, episode)
        } else if parts.count == 2 {
            self = .media(media)
        } else {
            return nil
        }
    }

    var mediaId: Int {
        switch self {
        case .media(let id), .episode(let id, _): return id
        }
    }

    var episode: Int? {
        if case .episode(_, let e) = self { return e }
        return nil
    }

    var string: String {
        switch self {
        case .media(let id): return "al:\(id)"
        case .episode(let id, let e): return "al:\(id):\(e)"
        }
    }
}

nonisolated enum AniListMapper {
    /// `mappings` (from ani.zip) adds the TV databases' ids, for skip-segment services that go by them.
    /// `tmdb`, when TMDB has the entry, comes first for the backdrop, logo and cast; the title, poster and
    /// description stay AniList's.
    static func item(_ m: ALMedia, language: TitleLanguage, history: WatchHistory.Snapshot? = nil,
                     mappings: AniZipMappings? = nil, tmdb: TMDBDetails? = nil) -> MediaItem {
        let id = AnimeID.media(m.id).string
        let progress = m.mediaListEntry?.progress ?? 0
        let aired = m.playableEpisodeCount
        var artwork: [ArtworkKind: String] = [:]
        if let cover = m.coverImage?.best { artwork[.poster] = cover }
        if let backdrop = tmdb?.backdropToken ?? m.bannerImage {
            artwork[.backdrop] = backdrop
            // Also stands in for the other service's picture when that can't be loaded.
            artwork[.thumb] = tmdb?.tmdbBackdrop ?? m.bannerImage ?? backdrop
        }
        else if let cover = m.coverImage?.best { artwork[.thumb] = cover }
        if let logo = tmdb?.logoToken { artwork[.logo] = logo }
        var providers: [String: String] = ["anilist": String(m.id)]
        if let mal = m.idMal { providers["mal"] = String(mal) }
        if let mappings { providers.merge(Self.tvIDs(mappings)) { own, _ in own } }
        if providers["tmdb"] == nil, let tmdbID = tmdb?.show?.id ?? tmdb?.movie?.id { providers["tmdb"] = String(tmdbID) }
        let resume = m.isMovie ? history?.entry(AnimeID.episode(m.id, 1).string) : nil
        return MediaItem(
            id: id,
            title: m.title.display(language),
            kind: m.isMovie ? .movie : .series,
            overview: overview(m, tmdb: tmdb),
            year: m.seasonYear ?? m.startDate?.year,
            endYear: m.endDate?.year,
            seriesStatus: m.isAiring ? .airing : (m.isFinished ? .ended : nil),
            unplayedCount: m.isMovie ? nil : max(0, aired - progress),
            durationSeconds: Double((m.duration ?? 0) * 60),
            resumePositionSeconds: resume?.resumeSeconds ?? 0,
            isPlayed: m.mediaListEntry?.status == .completed || (m.isMovie && (resume?.isPlayed ?? false)),
            isFavorite: m.isFavourite ?? false,
            lastPlayedDate: m.mediaListEntry?.updatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            seasonName: m.isMovie ? nil : seasonName(m, tmdb: tmdb),
            communityRating: m.averageScore.map { Double($0) / 10 },
            officialRating: formatLabel(m.format),
            genres: m.genres ?? [],
            artwork: artwork,
            providerIDs: providers,
            people: tmdb?.people ?? []
        )
    }

    /// AniList's description, which is of this season; TMDB's is mostly of how the show began. One that says
    /// next to nothing ("The third season of…") gives way to TMDB's of the same season.
    static func overview(_ m: ALMedia, tmdb: TMDBDetails?) -> String? {
        let own = m.plainDescription
        let length = own?.replacing(#/\(Source:[^)]*\)/#, with: "").count ?? 0
        if length >= shortDescription { return own }
        return tmdb?.ownOverview ?? own ?? tmdb?.overview
    }

    /// Characters. Of 200 popular anime, 6 have a shorter one, and all of those say only which season it is.
    private static let shortDescription = 100

    /// "Season 4", for one season of several.
    static func seasonName(_ m: ALMedia, tmdb: TMDBDetails?) -> String? {
        SeasonName.of([m.title.english, m.title.romaji].compactMap { $0 },
                      show: tmdb?.isShared == true ? tmdb?.show?.name : nil, number: tmdb?.tvdbSeason)
    }

    /// Every episode that can be played (aired so far), numbered as AniList counts them. Each field
    /// comes from TMDB first (`tmdb`), then ani.zip (`zip`), then AniList.
    static func episodes(_ m: ALMedia, zip: AniZipData?, tmdb: TMDBDetails? = nil, language: TitleLanguage,
                         history: WatchHistory.Snapshot) -> [MediaItem] {
        let count = max(m.playableEpisodeCount, 0)
        guard count > 0 else { return [] }
        let progress = m.mediaListEntry?.progress ?? 0
        let completed = m.mediaListEntry?.status == .completed
        let series = m.title.display(language)
        let season = m.isMovie ? nil : seasonName(m, tmdb: tmdb)
        let airing = Dictionary((m.airingSchedule?.nodes ?? []).map { ($0.episode, $0.airingAt) }, uniquingKeysWith: { a, _ in a })
        var providers: [String: String] = ["anilist": String(m.id)]
        if let mal = m.idMal { providers["mal"] = String(mal) }
        // By episode, read once: looked through for each episode, a long show took a second.
        let streams = Dictionary((m.streamingEpisodes ?? []).compactMap { stream in
            episodeNumber(inStreamingTitle: stream.title).map { ($0, stream) }
        }, uniquingKeysWith: { first, _ in first })
        return (1...count).map { number in
            let id = AnimeID.episode(m.id, number).string
            let z = zip?.episode(number)
            let t = tmdb?.episode(number)
            var episodeProviders = providers
            // Where TVDB has the episode: TheIntroDB goes by TV numbering, which differs from
            // AniList's on a split season (part 2's episode 1 is S01E13).
            if let season = z?.seasonNumber, let tvNumber = z?.episodeNumber {
                episodeProviders[SegmentLookupKey.tvdbSeason] = String(season)
                episodeProviders[SegmentLookupKey.tvdbEpisode] = String(tvNumber)
            }
            let streaming = streams[number]
            var artwork: [ArtworkKind: String] = [:]
            let backdrop = tmdb?.backdropToken ?? m.bannerImage
            if let image = TMDBImage.token(t?.still_path, .still) ?? z?.image ?? streaming?.thumbnail { artwork[.thumb] = image }
            else if let backdrop { artwork[.thumb] = backdrop }
            if let cover = m.coverImage?.best { artwork[.poster] = cover }
            if let backdrop { artwork[.backdrop] = backdrop }
            let watched = history.entry(id)
            let isPlayed = completed || number <= progress || (watched?.isPlayed ?? false)
            let aired = airing[number].map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? t?.airDate ?? z?.airDateValue
            var title = t?.meaningfulName ?? z?.bestTitle ?? Self.cleanStreamingTitle(streaming?.title) ?? "Episode \(number)"
            if m.isMovie && count == 1 { title = series }
            let overview = [t?.overview, z?.overview, z?.summary]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
            let minutes = t?.runtime ?? z?.runtime ?? z?.length ?? (m.isMovie ? tmdb?.movie?.runtime : nil) ?? m.duration ?? 0
            return MediaItem(
                id: id,
                title: title,
                kind: .episode,
                overview: overview,
                year: aired.map { Calendar.current.component(.year, from: $0) },
                durationSeconds: Double(minutes * 60),
                resumePositionSeconds: watched?.resumeSeconds ?? 0,
                isPlayed: isPlayed,
                lastPlayedDate: watched?.updatedAt,
                seriesName: series,
                seriesId: AnimeID.media(m.id).string,
                seasonName: season,
                episodeNumber: number,
                genres: m.genres ?? [],
                artwork: artwork,
                providerIDs: episodeProviders
            )
        }
    }

    /// The TV databases' ids of ani.zip's mappings, as provider ids.
    static func tvIDs(_ mappings: AniZipMappings) -> [String: String] {
        var ids: [String: String] = [:]
        if let tvdb = mappings.thetvdb_id { ids["tvdb"] = String(tvdb) }
        if let tmdb = mappings.themoviedb_id?.value, !tmdb.isEmpty { ids["tmdb"] = tmdb }
        if let imdb = mappings.imdb_id, !imdb.isEmpty { ids["imdb"] = imdb }
        return ids
    }

    static func formatLabel(_ format: String?) -> String? {
        switch format {
        case "TV": return "TV"
        case "TV_SHORT": return "TV Short"
        case "MOVIE": return "Movie"
        case "SPECIAL": return "Special"
        case "OVA": return "OVA"
        case "ONA": return "ONA"
        case "MUSIC": return "Music"
        default: return format
        }
    }

    static func statusLabel(_ status: String?) -> String? {
        switch status {
        case "FINISHED": return "Finished"
        case "RELEASING": return "Airing"
        case "NOT_YET_RELEASED": return "Upcoming"
        case "CANCELLED": return "Cancelled"
        case "HIATUS": return "Hiatus"
        default: return nil
        }
    }

    /// "Episode 5 - The Title" → 5.
    static func episodeNumber(inStreamingTitle title: String?) -> Int? {
        guard let title, let match = title.firstMatch(of: /^Episode\s+(\d+)/) else { return nil }
        return Int(match.1)
    }

    /// "Episode 5 - The Title" → "The Title".
    static func cleanStreamingTitle(_ title: String?) -> String? {
        guard let title else { return nil }
        let cleaned = title.replacing(/^Episode\s+\d+\s*[-–:]\s*/, with: "")
        return cleaned.isEmpty ? nil : cleaned
    }
}
