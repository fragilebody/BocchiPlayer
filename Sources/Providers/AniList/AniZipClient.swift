//
//  AniZipClient.swift
//  BocchiPlayer
//
//  api.ani.zip: per-episode titles, stills, air dates and runtimes, plus the anime's ids at AniDB,
//  TVDB, TMDB and IMDb. Episode lists and torrent searches both use it, as Shiru does.
//

import Foundation
import os
import KitaCore

nonisolated struct AniZipEpisode: Codable, Hashable, Sendable {
    var episode: String?
    var episodeNumber: Int?
    var absoluteEpisodeNumber: Int?
    var seasonNumber: Int?
    /// By language; ani.zip sends null for titles not known yet.
    var title: [String: String?]?
    var overview: String?
    var summary: String?
    var image: String?
    var airDate: String?
    var airDateUtc: String?
    var runtime: Int?
    var length: Int?
    var anidbEid: Int?
    var tvdbId: Int?

    /// English title, else romaji, else Japanese.
    var bestTitle: String? {
        guard let title else { return nil }
        return [title["en"] ?? nil, title["x-jat"] ?? nil, title["ja"] ?? nil].compactMap { $0 }.first { !$0.isEmpty }
    }

    var airDateValue: Date? {
        if let airDateUtc, let d = try? Self.instant.parse(airDateUtc) { return d }
        return airDate.flatMap { try? Self.day.parse($0) }
    }

    // Format styles are values, so these are shared; a formatter per call was slow.
    private static let instant = Date.ISO8601FormatStyle()
    private static let day = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
}

nonisolated struct AniZipMappings: Codable, Hashable, Sendable {
    var anidb_id: Int?
    var anilist_id: Int?
    var mal_id: Int?
    var kitsu_id: Int?
    var thetvdb_id: Int?
    var themoviedb_id: FlexibleID?
    var imdb_id: String?
    var type: String?
}

/// ani.zip sends some ids as numbers and some as strings.
nonisolated struct FlexibleID: Codable, Hashable, Sendable {
    var value: String
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) { value = String(i) } else { value = try c.decode(String.self) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(value)
    }
}

nonisolated struct AniZipData: Codable, Hashable, Sendable {
    /// Keyed "1", "2"… for regular episodes and "S1", "S2"… for specials.
    var episodes: [String: AniZipEpisode]?
    var episodeCount: Int?
    var specialCount: Int?
    var mappings: AniZipMappings?

    func episode(_ number: Int) -> AniZipEpisode? { episodes?[String(number)] }

    /// Whether the anime counts an episode 0 (a prologue AniList numbers as episode 1).
    var hasZeroEpisode: Bool { episodes?["0"] != nil }
}

nonisolated final class AniZipClient: Sendable {
    static let shared = AniZipClient()

    private let session: URLSession
    private let folder: URL?
    private let cache = OSAllocatedUnfairLock(initialState: [Int: (data: AniZipData, fetched: Date)]())
    /// An AniList entry's AniDB id from elsewhere (Fribb's anime-lists, `AnimeIDMap`).
    private let aniDBID: @Sendable (Int) async -> Int?
    private let now: @Sendable () -> Date

    private struct Kept: Codable { var fetched: Date; var data: AniZipData }

    init(session: URLSession = .shared, folder: URL? = AniZipClient.defaultFolder,
         aniDBID: @escaping @Sendable (Int) async -> Int? = { await AnimeIDMap.shared.aniDBID(aniList: $0) },
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.session = session
        self.folder = folder
        self.aniDBID = aniDBID
        self.now = now
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    static var defaultFolder: URL? {
        AnimeCatalog.defaultFolder?.deletingLastPathComponent().appendingPathComponent("AniZip", isDirectory: true)
    }

    /// Episode data for an AniList id (falling back to the MAL id). Nil when ani.zip has none.
    /// Kept in memory and on disk for `BocchiConstants.Cache.aniZip`; the kept copy is also used
    /// when ani.zip can't be reached.
    /// - Parameter episode: An episode the caller needs: a kept copy without its title is asked
    ///   again sooner (`isFresh`).
    func data(anilistId: Int, malId: Int?, needing episode: Int? = nil) async -> AniZipData? {
        (try? await answer(anilistId: anilistId, malId: malId, needing: episode)) ?? nil
    }

    /// `data`, waiting no longer than `limit`; then the kept copy, however old. The answer still
    /// comes in for the next time.
    func data(anilistId: Int, malId: Int?, waitingAtMost limit: Duration) async -> AniZipData? {
        await withTimeLimit(limit) { await self.data(anilistId: anilistId, malId: malId) } ?? kept(anilistId: anilistId)
    }

    /// ani.zip didn't answer, or not in a way that says anything about the anime.
    struct Unavailable: LocalizedError {
        var underlying: Error
        var errorDescription: String? { "ani.zip: \(underlying.localizedDescription)" }
    }

    /// `data`, telling "it has none" (nil) from "it couldn't be reached" (an error).
    func answer(anilistId: Int, malId: Int?, needing episode: Int? = nil) async throws -> AniZipData? {
        let kept = cache.withLock({ $0[anilistId] }) ?? readKept(anilistId)
        if let kept, Self.isFresh(kept.data, fetched: kept.fetched, now: now(), needing: episode) {
            return kept.data
        }
        var failure: Error?
        func fetch(_ query: String) async -> AniZipData? {
            do { return try await self.fetch(query) } catch { failure = error; return nil }
        }
        var result = await fetch("anilist_id=\(anilistId)")
        if result == nil, let malId { result = await fetch("mal_id=\(malId)") }
        // A new show's AniList entry at ani.zip can be a stub, without AniDB's id or any episode, while
        // its AniDB entry is complete: ask by the AniDB id the anime-lists give. Torrent sources such as
        // Anime Tosho search by AniDB's episode id only.
        if result?.mappings?.anidb_id == nil, let aniDB = await aniDBID(anilistId),
           var full = await fetch("anidb_id=\(aniDB)"), full.mappings?.anidb_id != nil {
            if full.mappings?.anilist_id == nil { full.mappings?.anilist_id = anilistId }
            if full.mappings?.mal_id == nil { full.mappings?.mal_id = malId ?? result?.mappings?.mal_id }
            result = full
        }
        guard let result else {
            if let kept { return kept.data }
            if let failure { throw Unavailable(underlying: failure) }
            return nil
        }
        let fetched = now()
        cache.withLock { $0[anilistId] = (result, fetched) }
        if let url = folder?.appendingPathComponent("\(anilistId).json"),
           let encoded = try? JSONEncoder().encode(Kept(fetched: fetched, data: result)) {
            try? encoded.write(to: url, options: .atomic)
        }
        return result
    }

    /// How long an answer is kept. One without AniDB's id is asked for again sooner: ani.zip or the
    /// anime-lists may link the entry any day.
    static func maxAge(_ data: AniZipData) -> TimeInterval {
        data.mappings?.anidb_id == nil ? BocchiConstants.Cache.aniZipUnlinked : BocchiConstants.Cache.aniZip
    }

    /// Whether a kept answer can be used as it is: younger than `maxAge`, and when an episode is
    /// needed, with that episode's title or younger than `missingEpisodeRetry`. An episode that has
    /// just come out is missing from the copy kept before it aired; ani.zip may have it now.
    static func isFresh(_ data: AniZipData, fetched: Date, now: Date, needing episode: Int?) -> Bool {
        let age = now.timeIntervalSince(fetched)
        guard age < maxAge(data) else { return false }
        if let episode, data.episode(episode)?.bestTitle == nil { return age < BocchiConstants.Cache.missingEpisodeRetry }
        return true
    }

    /// Forgets every kept answer, in memory and on disk.
    func clearCache() {
        cache.withLock { $0.removeAll() }
        guard let folder else { return }
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// The kept copy, however old, without asking ani.zip.
    func kept(anilistId: Int) -> AniZipData? {
        (cache.withLock({ $0[anilistId] }) ?? readKept(anilistId))?.data
    }

    /// The copy in memory, for a page being opened: `kept` may read a file.
    func inMemory(anilistId: Int) -> AniZipData? { cache.withLock { $0[anilistId]?.data } }

    private func readKept(_ anilistId: Int) -> (data: AniZipData, fetched: Date)? {
        guard let url = folder?.appendingPathComponent("\(anilistId).json"), let raw = try? Data(contentsOf: url),
              let kept = try? JSONDecoder().decode(Kept.self, from: raw) else { return nil }
        cache.withLock { $0[anilistId] = (kept.data, kept.fetched) }
        return (kept.data, kept.fetched)
    }

    /// - Returns: Nil when ani.zip has nothing for `query`, or nothing that can be read.
    private func fetch(_ query: String) async throws -> AniZipData? {
        guard let url = URL(string: "https://api.ani.zip/v1/episodes?\(query)") else { return nil }
        do {
            let (data, response) = try await session.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                if status == 404 || status == 400 { return nil }
                throw URLError(.badServerResponse)
            }
            return try JSONDecoder().decode(AniZipData.self, from: data)
        } catch {
            Log.network.error("ani.zip \(query, privacy: .public): \(error.localizedDescription, privacy: .public)")
            if error is DecodingError { return nil }
            throw error
        }
    }
}
