//
//  TMDBClient.swift
//  BocchiPlayer
//
//  TheMovieDB: episode titles, stills and descriptions, backdrops, logos and cast, which AniList
//  mostly lacks. Off unless a TMDB API Read Access Token is set (`Secrets.plist`, see
//  `Support/Secrets.example.plist`); without it everything comes from AniList and ani.zip as before.
//
//  Answers are kept in memory and on disk with when they were fetched, used as they are while
//  younger than their time limit, and used anyway when TMDB can't be reached. Two callers asking
//  the same thing at once share one request.
//
//  This product uses the TMDB API but is not endorsed or certified by TMDB.
//

import Foundation
import os
import KitaCore

nonisolated final class TMDBClient: Sendable {
    static let shared = TMDBClient()

    private let token: String?
    let session: URLSession
    /// The last answer with episodes for each AniList entry (`TMDBMetadata.inMemory`).
    let found = OSAllocatedUnfairLock(initialState: [Int: TMDBDetails?]())
    private let folder: URL?
    private let now: @Sendable () -> Date
    private let memory = OSAllocatedUnfairLock(initialState: [String: (value: any Sendable, fetched: Date)]())
    private let inFlight = OSAllocatedUnfairLock(initialState: [String: Task<(any Sendable)?, Never>]())

    private struct Kept<Value: Codable>: Codable {
        var fetched: Date
        var value: Value
    }

    init(token: String? = TMDBClient.configuredToken, session: URLSession = .uncached,
         folder: URL? = TMDBClient.defaultFolder, now: @escaping @Sendable () -> Date = { Date() }) {
        self.token = token
        self.session = session
        self.folder = folder
        self.now = now
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    var isEnabled: Bool { token != nil }

    /// The token from the app's `Secrets.plist` (`TMDBReadAccessToken`), which is kept out of git.
    static var configuredToken: String? { Secrets.tmdbToken }

    /// TMDB's settings page gives two credentials: the API Read Access Token (a JWT, sent in the
    /// Authorization header) and the short API Key (sent as `api_key`). Either works here.
    static func isReadAccessToken(_ credential: String) -> Bool { credential.contains(".") }

    static var defaultFolder: URL? {
        AnimeCatalog.defaultFolder?.deletingLastPathComponent().appendingPathComponent("TMDB", isDirectory: true)
    }

    // MARK: - Requests

    /// How a kept answer may be used, and who to tell when a newer one comes in after it was.
    struct Use: Sendable {
        var policy: CachePolicy = .fresh
        /// Any kept answer at once, renewed in the background when old.
        var prefersKept = false
        /// Only what is kept, however old; TMDB isn't asked.
        var keptOnly = false
        /// Called when renewing brought something else.
        var renewed: @Sendable () -> Void = {}
    }

    /// A series with its pictures and cast.
    func show(_ id: Int, _ use: Use = Use()) async -> TMDBShow? {
        await value("tv-\(id)", path: "/3/tv/\(id)",
                    query: ["append_to_response": "images,aggregate_credits", "include_image_language": "en,ja,null"],
                    use: use) { _ in BocchiConstants.Cache.tmdb }
    }

    /// A season's episodes. One still airing (or only just finished) is asked again sooner.
    /// - Parameter episode: An episode (TMDB's number) the caller needs: a kept season without its
    ///   name is asked again after `missingEpisodeRetry`, and waited for even with `prefersKept`.
    func season(_ number: Int, of show: Int, _ use: Use = Use(), needing episode: Int? = nil) async -> TMDBSeason? {
        await value("tv-\(show)-s\(number)", path: "/3/tv/\(show)/season/\(number)", query: [:], use: use,
                    keptIsMissing: { (season: TMDBSeason) in Self.lacks(season, episode: episode) }) { (season: TMDBSeason) in
            Self.maxAge(of: season, now: self.now(), needing: episode)
        }
    }

    /// A film with its pictures and cast.
    func movie(_ id: Int, _ use: Use = Use()) async -> TMDBMovie? {
        await value("movie-\(id)", path: "/3/movie/\(id)",
                    query: ["append_to_response": "images,credits", "include_image_language": "en,ja,null"],
                    use: use) { _ in BocchiConstants.Cache.tmdb }
    }

    /// The posters without text of a series, a season or a film, by its `path`; nil when TMDB doesn't answer or
    /// doesn't have it.
    func posters(of path: String, key: String) async -> [TMDBImageInfo]? {
        let images: TMDBImages? = await value("\(key)-posters", path: path + "/images", query: ["include_image_language": "null"],
                                              use: Use()) { _ in BocchiConstants.Cache.tmdbAiringSeason }
        return images.map { $0.posters ?? [] }
    }

    static func maxAge(of season: TMDBSeason, now: Date, needing episode: Int? = nil) -> TimeInterval {
        if lacks(season, episode: episode) { return BocchiConstants.Cache.missingEpisodeRetry }
        guard let last = season.lastAirDate,
              now.timeIntervalSince(last) > BocchiConstants.Cache.tmdbSettledSeason else { return BocchiConstants.Cache.tmdbAiringSeason }
        return BocchiConstants.Cache.tmdb
    }

    /// Whether `season` has no real name for `episode` (it came out after the season was kept,
    /// or TMDB still calls it "Episode N").
    static func lacks(_ season: TMDBSeason, episode: Int?) -> Bool {
        guard let episode else { return false }
        return season.episode(episode)?.meaningfulName == nil
    }

    // MARK: - Cache

    /// Forgets every kept answer, in memory and on disk.
    func clearCache() {
        memory.withLock { $0.removeAll() }
        found.withLock { $0.removeAll() }
        guard let folder else { return }
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// The kept answer while it is young enough, else TMDB's, else the kept one however old.
    /// - Parameter keptIsMissing: Whether an old kept answer lacks what the caller came for, so it waits
    ///   for TMDB's even with `prefersKept`.
    private func value<Value: Codable & Equatable & Sendable>(_ key: String, path: String, query: [String: String], use: Use,
                                                  keptIsMissing: (Value) -> Bool = { _ in false },
                                                  maxAge: @escaping @Sendable (Value) -> TimeInterval) async -> Value? {
        guard token != nil else { return nil }
        let kept: (value: Value, fetched: Date)? = keptValue(key)
        if use.keptOnly { return kept?.value }
        if use.policy == .fresh, let kept {
            if now().timeIntervalSince(kept.fetched) < maxAge(kept.value) { return kept.value }
            if use.prefersKept, !keptIsMissing(kept.value) {
                Task.detached(priority: .utility) {
                    let new: Value? = await self.fetchShared(key, path: path, query: query)
                    if let new, new != kept.value { use.renewed() }
                }
                return kept.value
            }
        }
        return await fetchShared(key, path: path, query: query) ?? kept?.value
    }

    private func keptValue<Value: Codable & Sendable>(_ key: String) -> (value: Value, fetched: Date)? {
        if let hit = memory.withLock({ $0[key] }), let value = hit.value as? Value { return (value, hit.fetched) }
        guard let url = folder?.appendingPathComponent("\(key).json"), let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(Kept<Value>.self, from: data) else { return nil }
        memory.withLock { $0[key] = (stored.value, stored.fetched) }
        return (stored.value, stored.fetched)
    }

    private func fetchShared<Value: Codable & Sendable>(_ key: String, path: String, query: [String: String]) async -> Value? {
        let task = inFlight.withLock { tasks -> Task<(any Sendable)?, Never> in
            if let running = tasks[key] { return running }
            let task = Task<(any Sendable)?, Never> {
                let value: Value? = await self.fetch(path, query: query)
                if let value { self.keep(key, value) }
                return value
            }
            tasks[key] = task
            return task
        }
        let result = await task.value
        inFlight.withLock { _ = $0.removeValue(forKey: key) }
        return result as? Value
    }

    private func keep<Value: Codable & Sendable>(_ key: String, _ value: Value) {
        let fetched = now()
        memory.withLock { $0[key] = (value, fetched) }
        guard let url = folder?.appendingPathComponent("\(key).json"),
              let data = try? JSONEncoder().encode(Kept(fetched: fetched, value: value)) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func fetch<Value: Decodable>(_ path: String, query: [String: String]) async -> Value? {
        guard let token, var components = URLComponents(string: "https://api.themoviedb.org" + path) else { return nil }
        let usesHeader = Self.isReadAccessToken(token)
        components.queryItems = [URLQueryItem(name: "language", value: "en-US")]
            + query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            + (usesHeader ? [] : [URLQueryItem(name: "api_key", value: token)])
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        if usesHeader { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                Log.network.error("TMDB \(path, privacy: .public): HTTP \(status)")
                return nil
            }
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            Log.network.error("TMDB \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
