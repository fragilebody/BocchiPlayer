//
//  TMDBMetadata.swift
//  BocchiPlayer
//
//  An AniList entry's TMDB data. The entry is found at TMDB through the anime id list KitaCore keeps
//  for skip segments (Fribb/anime-lists: series, season and episode offset, or the film), so a
//  second cour TMDB keeps in season 1 gets episodes 13 onwards.
//
//  Its backdrop is TMDB's while only one season is out, the one from when that was over. Of several, it comes from
//  elsewhere first (`BackdropClient`):
//  Crunchyroll's or Netflix's picture of the show for the newest, or the season's own at Kitsu.
//

import Foundation
import os
import KitaCore

/// What TMDB has for one AniList entry: its series and season, or its film. With a backdrop from
/// elsewhere, which goes first.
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
    /// The address of a backdrop from another service, when that goes before TMDB's; or a token, of one TMDB had before.
    var otherBackdrop: String?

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
        otherBackdrop ?? tmdbBackdrop
    }

    var tmdbBackdrop: String? {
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

    var isEmpty: Bool { show == nil && season == nil && movie == nil && otherBackdrop == nil }
}

nonisolated enum TMDBMetadata {
    /// The last answer for an entry, from memory, also "nothing"; nil when it hasn't been asked for.
    /// Finding it again takes looking through the anime id list, and a page being opened can't wait.
    static func inMemory(_ mediaId: Int, client: TMDBClient = .shared) -> TMDBDetails?? { client.found.withLock { $0[mediaId] } }

    /// Throws when that can't be known now.
    typealias Placement = @Sendable (Int) async throws -> TMDBPlacement?
    /// By the anime id list.
    static let placed: Placement = { try await AnimeIDMap.shared.tmdbPlacement(aniList: $0) }

    /// The address of the backdrop that goes before TMDB's current one, by where the anime id list places the entry.
    typealias Backdrop = @Sendable (ALMedia, TMDBPlacement?, TMDBClient.Use) async -> String?
    static let otherBackdrop: Backdrop = {
        #if DEBUG
        // Tests run in the app: their made-up anime are neither asked for nor kept.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return nil }
        #endif
        return await BackdropClient.shared.backdrop(for: $0, placed: $1, $2)
    }

    /// `media`'s TMDB data, or nil when TMDB is off or has nothing for it.
    /// - Parameters:
    ///   - mappings: ani.zip's ids, for a film the anime id list doesn't place.
    ///   - placement: Where an entry sits at TMDB.
    ///   - backdrop: Asked for every series.
    ///   - includesEpisodes: Also the season's episodes; without them, only the series' pictures,
    ///     description and cast (a banner).
    ///   - policy: With `.fresh`, any copy kept on disk comes at once. When it was old and TMDB has
    ///     something new, `changed` is told once that is in.
    ///   - episode: An episode (AniList's number) the caller needs: a kept season without it is
    ///     asked again (`TMDBClient.season(_:of:_:needing:)`).
    static func details(for media: ALMedia, mappings: AniZipMappings?, includesEpisodes: Bool = true,
                        client: TMDBClient = .shared, placement: @escaping Placement = placed, backdrop: @escaping Backdrop = otherBackdrop,
                        policy: CachePolicy = .fresh, needing episode: Int? = nil,
                        changed: @escaping @Sendable (Int) -> Void = { NotificationCenter.postAnimeDataChanged($0) }) async -> TMDBDetails? {
        guard client.isEnabled else { return nil }
        let look = { @Sendable (use: TMDBClient.Use) -> TMDBDetails? in
            let (details, isAnswer) = await look(up: media, mappings: mappings, includesEpisodes: includesEpisodes, client: client,
                                                 placement: placement, backdrop: backdrop, use: use, needing: episode)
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
                             placement: Placement, backdrop: @escaping Backdrop, use: TMDBClient.Use, needing episode: Int?) async -> (details: TMDBDetails?, isAnswer: Bool) {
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
                details.otherBackdrop = isListKnown ? await backdrop(media, nil, use) : nil
                return (details.isEmpty ? nil : details, isListKnown)
            }
            details.seasonNumber = placed.season
            details.episodeOffset = placed.episodeOffset
            details.isShared = placed.isShared
            details.tvdbSeason = placed.tvdbSeason
            let isOnlySeason = BackdropClient.Question.season(media, placed) == .only
            // TMDB's current one is nearly as good then, so it isn't waited for long.
            async let other = isOnlySeason ? withTimeLimit(BocchiConstants.TMDB.serverWait) { await backdrop(media, placed, use) } ?? nil
                : backdrop(media, placed, use)
            async let show = client.show(tvID, use)
            if includesEpisodes, let number = placed.season {
                details.season = await client.season(number, of: tvID, use,
                                                     needing: episode.map { $0 + placed.episodeOffset })
            }
            details.show = await show
            let found = await other, saved = found.flatMap { TMDBImage.token(address: $0, .backdrop) }
            // With one season out, TMDB's goes before other services'.
            details.otherBackdrop = saved ?? (isOnlySeason && details.tmdbBackdrop != nil ? nil : found)
        }
        return (details.isEmpty ? nil : details, details.show != nil || details.movie != nil)
    }

    /// `details(for:)`, waiting no longer than `limit`: what is kept comes at once. A fetch that takes
    /// longer goes on in the background, and an open page hears of it when it brings more than what was
    /// kept. (Only then: the page asks again, so a part that never comes would have it ask forever.)
    static func details(for media: ALMedia, mappings: AniZipMappings?, includesEpisodes: Bool = true,
                        client: TMDBClient = .shared, placement: @escaping Placement = placed, backdrop: @escaping Backdrop = otherBackdrop,
                        policy: CachePolicy = .fresh, needing episode: Int? = nil, waitingAtMost limit: Duration,
                        changed: @escaping @Sendable (Int) -> Void = { NotificationCenter.postAnimeDataChanged($0) }) async -> TMDBDetails? {
        guard client.isEnabled else { return nil }
        let work = Task.detached(priority: .userInitiated) {
            await details(for: media, mappings: mappings, includesEpisodes: includesEpisodes, client: client,
                          placement: placement, backdrop: backdrop, policy: policy, needing: episode, changed: changed)
        }
        if let details = await withTimeLimit(limit, { await work.value }) { return details }
        // The limit is for the id list, which may be what takes so long.
        let shown = await withTimeLimit(.milliseconds(100)) {
            await look(up: media, mappings: mappings, includesEpisodes: includesEpisodes, client: client, placement: placement,
                       backdrop: backdrop, use: TMDBClient.Use(keptOnly: true), needing: nil).details
        } ?? nil
        Task.detached(priority: .utility) {
            if let late = await work.value, late != shown { changed(media.id) }
        }
        return shown
    }

    /// The addresses of an anime's backdrops for Home's banner, the best first, waiting no longer than `limit`
    /// for one not kept yet; none when TMDB is off, there are none, or it takes longer.
    static func backdrops(for media: ALMedia, pixelWidth: Int, waitingAtMost limit: Duration = BocchiConstants.TMDB.wait) async -> [String] {
        let found = await details(for: media, mappings: AniZipClient.shared.kept(anilistId: media.id)?.mappings,
                                  includesEpisodes: false, waitingAtMost: limit)
        return [found?.otherBackdrop, found?.tmdbBackdrop].compactMap { $0 }.map {
            TMDBImage.url(token: $0, pixelWidth: pixelWidth)?.absoluteString ?? $0
        }
    }
}
