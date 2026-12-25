//
//  TMDBMetadata.swift
//  BocchiPlayer
//
//  An AniList entry's TMDB data. The entry is found at TMDB through the anime id list KitaCore keeps
//  for skip segments (Fribb/anime-lists: series, season and episode offset, or the film), so a
//  second cour TMDB keeps in season 1 gets episodes 13 onwards.
//
//  TMDB's backdrops are of the whole show. An entry that shares its show with other seasons takes
//  Kitsu's banner instead, which is its own, where there is one.
//

import Foundation
import os
import KitaCore

/// What TMDB has for one AniList entry: its series and season, or its film. With Kitsu's banner for one
/// season of several.
nonisolated struct TMDBDetails: Equatable, Sendable {
    var show: TMDBShow?
    var season: TMDBSeason?
    var seasonNumber: Int?
    /// TMDB episodes of the season before the entry's first.
    var episodeOffset = 0
    var movie: TMDBMovie?
    /// Whether the series has other entries' seasons too: then its pictures and description may be theirs.
    var isShared = false
    /// The season at TVDB.
    var tvdbSeason: Int?
    /// The address of this season's own banner.
    var seasonBanner: String?

    /// TMDB's episode for the entry's episode `number`.
    func episode(_ number: Int) -> TMDBEpisode? { season?.episode(number + episodeOffset) }

    /// The season's description, else the series', else the film's.
    var overview: String? {
        let candidates = [season?.overview, seasonNumber.flatMap { show?.season($0)?.overview }, show?.overview, movie?.overview]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }

    /// The description, when it is this entry's own and not of the show's beginning or another season.
    var ownOverview: String? {
        guard isShared else { return overview }
        // Further into a season, TMDB's has several entries in one.
        guard episodeOffset == 0 else { return nil }
        if seasonNumber == 1 { return overview }
        return [season?.overview, seasonNumber.flatMap { show?.season($0)?.overview }]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }

    var backdropToken: String? {
        if let seasonBanner { return seasonBanner }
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

    var isEmpty: Bool { show == nil && season == nil && movie == nil && seasonBanner == nil }
}

nonisolated enum TMDBMetadata {
    /// The last answer for an entry, from memory, also "nothing"; nil when it hasn't been asked for.
    /// Finding it again takes looking through the anime id list, and a page being opened can't wait.
    static func inMemory(_ mediaId: Int, client: TMDBClient = .shared) -> TMDBDetails?? { client.found.withLock { $0[mediaId] } }

    /// Throws when that can't be known now.
    typealias Placement = @Sendable (Int) async throws -> TMDBPlacement?
    /// By the anime id list.
    static let placed: Placement = { try await AnimeIDMap.shared.tmdbPlacement(aniList: $0) }

    /// The address of an entry's own banner.
    typealias Banner = @Sendable (ALMedia, TMDBClient.Use) async -> String?
    static let kitsuBanner: Banner = { media, use in
        guard let id = media.idMal else { return nil }
        return await KitsuClient.shared.banner(malID: id, use)
    }

    /// `media`'s TMDB data, or nil when TMDB is off or has nothing for it.
    /// - Parameters:
    ///   - mappings: ani.zip's ids, for a film the anime id list doesn't place.
    ///   - placement: Where an entry sits at TMDB.
    ///   - banner: Asked for one season of several, and for a series TMDB doesn't have.
    ///   - includesEpisodes: Also the season's episodes; without them, only the series' pictures,
    ///     description and cast (a banner).
    ///   - policy: With `.fresh`, any copy kept on disk comes at once. When it was old and TMDB has
    ///     something new, `changed` is told once that is in.
    ///   - episode: An episode (AniList's number) the caller needs: a kept season without it is
    ///     asked again (`TMDBClient.season(_:of:_:needing:)`).
    static func details(for media: ALMedia, mappings: AniZipMappings?, includesEpisodes: Bool = true,
                        client: TMDBClient = .shared, placement: @escaping Placement = placed, banner: @escaping Banner = kitsuBanner,
                        policy: CachePolicy = .fresh, needing episode: Int? = nil,
                        changed: @escaping @Sendable (Int) -> Void = { NotificationCenter.postAnimeDataChanged($0) }) async -> TMDBDetails? {
        guard client.isEnabled else { return nil }
        let look = { @Sendable (use: TMDBClient.Use) -> TMDBDetails? in
            let (details, isAnswer) = await look(up: media, mappings: mappings, includesEpisodes: includesEpisodes, client: client,
                                                 placement: placement, banner: banner, use: use, needing: episode)
            if includesEpisodes, isAnswer { client.found.withLock { $0[media.id] = .some(details) } }
            return details
        }
        return await look(TMDBClient.Use(policy: policy, prefersKept: true) {
            Task.detached {
                _ = await look(TMDBClient.Use(prefersKept: true))
                changed(media.id)
            }
        })
    }

    /// - Returns: `isAnswer` is false when something couldn't be asked, so what is missing may be there.
    private static func look(up media: ALMedia, mappings: AniZipMappings?, includesEpisodes: Bool, client: TMDBClient,
                             placement: Placement, banner: Banner, use: TMDBClient.Use, needing episode: Int?) async -> (details: TMDBDetails?, isAnswer: Bool) {
        var placed: TMDBPlacement?
        var isListKnown = true
        do { placed = try await placement(media.id) } catch { isListKnown = false }
        var details = TMDBDetails()
        if media.isMovie {
            let fromList = placed?.movieID
            let fromAniZip = mappings?.type?.uppercased() == "MOVIE" ? mappings?.themoviedb_id.flatMap { Int($0.value) } : nil
            guard let id = fromList ?? fromAniZip else { return (nil, isListKnown && mappings != nil) }
            details.movie = await client.movie(id, use)
        } else {
            guard let placed, let tvID = placed.tvID else {
                // Mostly a season so new that the list doesn't have it yet.
                details.seasonBanner = isListKnown ? await banner(media, use) : nil
                return (details.isEmpty ? nil : details, isListKnown)
            }
            details.seasonNumber = placed.season
            details.episodeOffset = placed.episodeOffset
            details.isShared = placed.isShared
            details.tvdbSeason = placed.tvdbSeason
            async let own = placed.isShared ? banner(media, use) : nil
            async let show = client.show(tvID, use)
            if includesEpisodes, let number = placed.season {
                details.season = await client.season(number, of: tvID, use,
                                                     needing: episode.map { $0 + placed.episodeOffset })
            }
            details.show = await show
            details.seasonBanner = await own
        }
        return (details.isEmpty ? nil : details, details.show != nil || details.movie != nil)
    }

    /// `details(for:)`, waiting no longer than `limit`: what is kept comes at once. A fetch that takes
    /// longer goes on in the background, and an open page hears of it when it brings more than what was
    /// kept. (Only then: the page asks again, so a part that never comes would have it ask forever.)
    static func details(for media: ALMedia, mappings: AniZipMappings?, includesEpisodes: Bool = true,
                        client: TMDBClient = .shared, placement: @escaping Placement = placed, banner: @escaping Banner = kitsuBanner,
                        policy: CachePolicy = .fresh, needing episode: Int? = nil, waitingAtMost limit: Duration,
                        changed: @escaping @Sendable (Int) -> Void = { NotificationCenter.postAnimeDataChanged($0) }) async -> TMDBDetails? {
        guard client.isEnabled else { return nil }
        let work = Task.detached(priority: .userInitiated) {
            await details(for: media, mappings: mappings, includesEpisodes: includesEpisodes, client: client,
                          placement: placement, banner: banner, policy: policy, needing: episode, changed: changed)
        }
        if let details = await withTimeLimit(limit, { await work.value }) { return details }
        // The limit is for the id list, which may be what takes so long.
        let shown = await withTimeLimit(.milliseconds(100)) {
            await look(up: media, mappings: mappings, includesEpisodes: includesEpisodes, client: client, placement: placement,
                       banner: banner, use: TMDBClient.Use(keptOnly: true), needing: nil).details
        } ?? nil
        Task.detached(priority: .utility) {
            if let late = await work.value, late != shown { changed(media.id) }
        }
        return shown
    }

    /// The address of an anime's backdrop for Home's banner, waiting no longer than `limit` for one not
    /// kept yet; nil when TMDB is off, there is none, or it takes longer.
    static func backdrop(for media: ALMedia, pixelWidth: Int, waitingAtMost limit: Duration = BocchiConstants.TMDB.wait) async -> String? {
        await details(for: media, mappings: AniZipClient.shared.kept(anilistId: media.id)?.mappings,
                      includesEpisodes: false, waitingAtMost: limit)?.backdropToken.map {
            TMDBImage.url(token: $0, pixelWidth: pixelWidth)?.absoluteString ?? $0
        }
    }
}
