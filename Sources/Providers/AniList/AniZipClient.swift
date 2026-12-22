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

/// Episode data, kept in memory and on disk by how old it is (`maxAge`), also "it has none". An old copy
/// is used at once and renewed in the background; everyone asking for the same anime shares one request.
nonisolated final class AniZipClient: Sendable {
    static let shared = AniZipClient()

    let session: URLSession
    private let folder: URL?
    private let cache = OSAllocatedUnfairLock(initialState: [Int: Kept]())
    private let inFlight = OSAllocatedUnfairLock(initialState: [Int: Task<AniZipData?, any Error>]())
    /// An AniList entry's AniDB id from elsewhere (Fribb's anime-lists, `AnimeIDMap`).
    private let aniDBID: @Sendable (Int) async -> Int?
    private let now: @Sendable () -> Date
    /// Told of an anime whose data came in, or changed, after a caller was answered without it.
    private let changed: @Sendable (Int) -> Void

    /// `data` is nil when ani.zip has none.
    private struct Kept: Codable { var fetched: Date; var data: AniZipData? }

    init(session: URLSession = .uncached, folder: URL? = AniZipClient.defaultFolder,
         aniDBID: @escaping @Sendable (Int) async -> Int? = { await AnimeIDMap.shared.aniDBID(aniList: $0) },
         now: @escaping @Sendable () -> Date = { Date() },
         changed: @escaping @Sendable (Int) -> Void = { NotificationCenter.postAnimeDataChanged($0) }) {
        self.session = session
        self.folder = folder
        self.aniDBID = aniDBID
        self.now = now
        self.changed = changed
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    static var defaultFolder: URL? {
        AnimeCatalog.defaultFolder?.deletingLastPathComponent().appendingPathComponent("AniZip", isDirectory: true)
    }

    // MARK: - Asking

    /// Episode data for an AniList id (falling back to the MAL id). Nil when ani.zip has none, or can't be
    /// reached and nothing is kept. A kept copy comes at once, however old; the new one is there the next time.
    /// - Parameter episode: An episode the caller needs. A kept copy without its title is asked again sooner
    ///   (`isFresh`), and then waited for.
    /// - Parameter needingIDs: For finding a torrent: some sources search by AniDB's ids only. An old copy
    ///   without them isn't enough; the entry may have been linked since.
    func data(anilistId: Int, malId: Int?, needing episode: Int? = nil, needingIDs: Bool = false,
              policy: CachePolicy = .fresh) async -> AniZipData? {
        if policy == .fresh, let kept = keptCopy(anilistId), kept.data != nil, !Self.lacks(kept.data, episode: episode) {
            if isFresh(kept, needing: episode) { return kept.data }
            if !needingIDs || kept.data?.mappings?.anidb_id != nil {
                renew(anilistId, malId, shown: kept.data)
                return kept.data
            }
        }
        return (try? await answer(anilistId: anilistId, malId: malId, needing: episode, policy: policy)) ?? nil
    }

    /// `data`, waiting no longer than `limit`; then the kept copy, however old. An open page hears of the
    /// answer when it comes in after all.
    func data(anilistId: Int, malId: Int?, needing episode: Int? = nil, needingIDs: Bool = false, policy: CachePolicy = .fresh,
              waitingAtMost limit: Duration) async -> AniZipData? {
        if let answer = await withTimeLimit(limit, {
            await self.data(anilistId: anilistId, malId: malId, needing: episode, needingIDs: needingIDs, policy: policy)
        }) {
            return answer
        }
        let kept = kept(anilistId: anilistId)
        renew(anilistId, malId, shown: kept)
        return kept
    }

    /// ani.zip didn't answer, or not in a way that says anything about the anime.
    struct Unavailable: LocalizedError {
        var underlying: Error
        var errorDescription: String? { "ani.zip: \(underlying.localizedDescription)" }
    }

    /// ani.zip's answer, unless the kept one is still fresh. Tells "it has none" (nil) from "it couldn't be
    /// reached" (an error; with an old copy kept, that copy).
    func answer(anilistId: Int, malId: Int?, needing episode: Int? = nil, policy: CachePolicy = .fresh) async throws -> AniZipData? {
        let kept = keptCopy(anilistId)
        if policy == .fresh, let kept, isFresh(kept, needing: episode) { return kept.data }
        do {
            return try await shared(anilistId, malId)
        } catch {
            if let data = kept?.data { return data }
            throw error
        }
    }

    /// Asks again in the background, and tells when that brings something else than what was `shown`.
    private func renew(_ anilistId: Int, _ malId: Int?, shown: AniZipData?) {
        Task.detached(priority: .utility) {
            guard let new = try? await self.shared(anilistId, malId), new != shown else { return }
            self.changed(anilistId)
        }
    }

    /// One request for everyone asking about the anime meanwhile. It goes on when a caller stops waiting.
    private func shared(_ anilistId: Int, _ malId: Int?) async throws -> AniZipData? {
        let task = inFlight.withLock { tasks in
            if let running = tasks[anilistId] { return running }
            let task = Task.detached(priority: .userInitiated) {
                defer { self.inFlight.withLock { _ = $0.removeValue(forKey: anilistId) } }
                // Once it had data, "none" is a hiccup.
                let data = try await self.ask(anilistId, malId) ?? self.kept(anilistId: anilistId)
                self.keep(anilistId, data)
                return data
            }
            tasks[anilistId] = task
            return task
        }
        return try await task.value
    }

    private func ask(_ anilistId: Int, _ malId: Int?) async throws -> AniZipData? {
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
        if result == nil, let failure { throw Unavailable(underlying: failure) }
        return result
    }

    // MARK: - Keeping

    /// How long an answer is kept. One without AniDB's id is asked for again sooner: ani.zip or the
    /// anime-lists may link the entry any day.
    static func maxAge(_ data: AniZipData?) -> TimeInterval {
        data?.mappings?.anidb_id == nil ? BocchiConstants.Cache.aniZipUnlinked : BocchiConstants.Cache.aniZip
    }

    /// Whether a kept answer can be used as it is: younger than `maxAge`, and when an episode is
    /// needed, with that episode's title or younger than `missingEpisodeRetry`. An episode that has
    /// just come out is missing from the copy kept before it aired; ani.zip may have it now.
    static func isFresh(_ data: AniZipData?, fetched: Date, now: Date, needing episode: Int?) -> Bool {
        let age = now.timeIntervalSince(fetched)
        guard age < maxAge(data) else { return false }
        return !lacks(data, episode: episode) || age < BocchiConstants.Cache.missingEpisodeRetry
    }

    /// Whether `data` has episodes, but no title for this one.
    private static func lacks(_ data: AniZipData?, episode: Int?) -> Bool {
        guard let episode, let data else { return false }
        return data.episode(episode)?.bestTitle == nil
    }

    private func isFresh(_ kept: Kept, needing episode: Int?) -> Bool {
        Self.isFresh(kept.data, fetched: kept.fetched, now: now(), needing: episode)
    }

    /// Forgets every kept answer, in memory and on disk.
    func clearCache() {
        cache.withLock { $0.removeAll() }
        guard let folder else { return }
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// The kept copy, however old, without asking ani.zip.
    func kept(anilistId: Int) -> AniZipData? { keptCopy(anilistId)?.data }

    /// The answer in memory, also "it has none", for a page being opened: `kept` may read a file. Nil when
    /// it hasn't been asked for.
    func inMemory(anilistId: Int) -> AniZipData?? { cache.withLock { $0[anilistId].map(\.data) } }

    private func keptCopy(_ anilistId: Int) -> Kept? {
        if let kept = cache.withLock({ $0[anilistId] }) { return kept }
        guard let url = file(anilistId), let raw = try? Data(contentsOf: url),
              let kept = try? JSONDecoder().decode(Kept.self, from: raw) else { return nil }
        // Not over an answer that came in meanwhile.
        return cache.withLock { cache in
            if let newer = cache[anilistId] { return newer }
            cache[anilistId] = kept
            return kept
        }
    }

    private func keep(_ anilistId: Int, _ data: AniZipData?) {
        let kept = Kept(fetched: now(), data: data)
        cache.withLock { $0[anilistId] = kept }
        if let url = file(anilistId), let encoded = try? JSONEncoder().encode(kept) { try? encoded.write(to: url, options: .atomic) }
    }

    private func file(_ anilistId: Int) -> URL? { folder?.appendingPathComponent("\(anilistId).json") }

    /// - Returns: Nil when ani.zip has nothing for `query`. An answer that can't be read is an error: it can
    ///   be anything, such as a page about an outage.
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
            throw error
        }
    }
}
