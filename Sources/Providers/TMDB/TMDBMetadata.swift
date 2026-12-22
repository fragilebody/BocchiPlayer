//
//  TMDBMetadata.swift
//  BocchiPlayer
//
//  An AniList entry's TMDB data. The entry is found at TMDB through the anime id list KitaCore keeps
//  for skip segments (Fribb/anime-lists: series, season and episode offset, or the film), so a
//  second cour TMDB keeps in season 1 gets episodes 13 onwards.
//

import Foundation
import os
import KitaCore

/// What TMDB has for one AniList entry: its series and season, or its film.
nonisolated struct TMDBDetails: Sendable {
    var show: TMDBShow?
    var season: TMDBSeason?
    var seasonNumber: Int?
    /// TMDB episodes of the season before the entry's first.
    var episodeOffset = 0
    var movie: TMDBMovie?

    /// TMDB's episode for the entry's episode `number`.
    func episode(_ number: Int) -> TMDBEpisode? { season?.episode(number + episodeOffset) }

    /// The season's description, else the series', else the film's.
    var overview: String? {
        let candidates = [season?.overview, seasonNumber.flatMap { show?.season($0)?.overview }, show?.overview, movie?.overview]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }

    var backdropToken: String? {
        let images = show?.images ?? movie?.images
        return TMDBImage.token(images?.bestBackdrop ?? show?.backdrop_path ?? movie?.backdrop_path, .backdrop)
    }

    var logoToken: String? { TMDBImage.token((show?.images ?? movie?.images)?.bestLogo, .logo) }

    /// The cast in billing order, with the character each plays.
    var people: [MediaPerson] {
        let cast = (show?.aggregate_credits ?? movie?.credits)?.cast ?? []
        return cast.sorted { ($0.order ?? .max) < ($1.order ?? .max) }
            .prefix(BocchiConstants.TMDB.castLimit)
            .map { MediaPerson(personId: "tmdb-\($0.id)", name: $0.name, role: $0.characterName, kind: "Actor",
                               imageToken: TMDBImage.token($0.profile_path, .profile)) }
    }

    var isEmpty: Bool { show == nil && season == nil && movie == nil }
}

nonisolated enum TMDBMetadata {
    /// The last answer with episodes for each entry, also "nothing": finding it again takes looking
    /// through the anime id list, and a page being opened can't wait.
    private static let found = OSAllocatedUnfairLock(initialState: [Int: TMDBDetails?]())

    /// The last answer for an entry, from memory; nil when it hasn't been asked for.
    static func inMemory(_ mediaId: Int) -> TMDBDetails?? { found.withLock { $0[mediaId] } }

    static func forget() { found.withLock { $0.removeAll() } }

    /// `media`'s TMDB data, or nil when TMDB is off or has nothing for it.
    /// - Parameters:
    ///   - mappings: ani.zip's ids, for a film the anime id list doesn't place.
    ///   - includesEpisodes: Also the season's episodes; without them, only the series' pictures,
    ///     description and cast (a banner).
    ///   - preferKept: Any copy kept on disk at once (refreshed in the background when old).
    ///   - episode: An episode (AniList's number) the caller needs: a kept season without it is
    ///     asked again (`TMDBClient.season(_:of:preferKept:needing:)`).
    static func details(for media: ALMedia, mappings: AniZipMappings?, includesEpisodes: Bool = true,
                        client: TMDBClient = .shared, ids: AnimeIDMap = .shared,
                        preferKept: Bool = true, needing episode: Int? = nil) async -> TMDBDetails? {
        guard client.isEnabled else { return nil }
        let details = await look(up: media, mappings: mappings, includesEpisodes: includesEpisodes, client: client, ids: ids,
                                 preferKept: preferKept, needing: episode)
        if includesEpisodes, client === TMDBClient.shared { found.withLock { $0[media.id] = .some(details) } }
        return details
    }

    private static func look(up media: ALMedia, mappings: AniZipMappings?, includesEpisodes: Bool, client: TMDBClient,
                             ids: AnimeIDMap, preferKept: Bool, needing episode: Int?) async -> TMDBDetails? {
        let placement = await ids.tmdbPlacement(aniList: media.id)
        var details = TMDBDetails()
        if media.isMovie {
            let fromList = placement?.movieID
            let fromAniZip = mappings?.type?.uppercased() == "MOVIE" ? mappings?.themoviedb_id.flatMap { Int($0.value) } : nil
            guard let id = fromList ?? fromAniZip else { return nil }
            details.movie = await client.movie(id, preferKept: preferKept)
        } else {
            guard let placement, let tvID = placement.tvID else { return nil }
            details.seasonNumber = placement.season
            details.episodeOffset = placement.episodeOffset
            async let show = client.show(tvID, preferKept: preferKept)
            if includesEpisodes, let number = placement.season {
                details.season = await client.season(number, of: tvID, preferKept: preferKept,
                                                     needing: episode.map { $0 + placement.episodeOffset })
            }
            details.show = await show
        }
        return details.isEmpty ? nil : details
    }

    /// `details(for:)`, waiting no longer than `limit`: what is kept comes at once, and a first fetch
    /// that takes longer goes on in the background, so the next visit has it.
    static func details(for media: ALMedia, mappings: AniZipMappings?, includesEpisodes: Bool = true,
                        needing episode: Int? = nil, waitingAtMost limit: Duration) async -> TMDBDetails? {
        guard TMDBClient.shared.isEnabled else { return nil }
        return await withTimeLimit(limit) {
            await details(for: media, mappings: mappings, includesEpisodes: includesEpisodes, needing: episode)
        } ?? nil
    }

    /// The series' or film's TMDB backdrop for a banner, waiting no longer than `limit` for one not
    /// kept yet; nil when TMDB is off, has nothing, or takes longer.
    static func backdrop(for media: ALMedia, waitingAtMost limit: Duration = BocchiConstants.TMDB.wait) async -> String? {
        await details(for: media, mappings: AniZipClient.shared.kept(anilistId: media.id)?.mappings,
                      includesEpisodes: false, waitingAtMost: limit)?.backdropToken
    }
}
