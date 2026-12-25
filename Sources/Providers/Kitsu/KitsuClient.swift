//
//  KitsuClient.swift
//  BocchiPlayer
//
//  Kitsu's banners. Like AniList it has an entry for every season, but banners as large as they were
//  uploaded; TMDB's backdrops are of the whole show. Used for anime that share a show at TMDB
//  (`TMDBMetadata`). Only the banner is asked for.
//

import Foundation
import ImageIO
import os
import KitaCore

actor KitsuClient {
    static let shared = KitsuClient()

    /// `banner` is nil when Kitsu has none.
    private struct Kept: Codable { var fetched: Date; var banner: String? }

    private let session: URLSession
    private let file: URL?
    private let now: @Sendable () -> Date
    /// By MyAnimeList id.
    private lazy var kept: [Int: Kept] = read()
    private var inFlight: [Int: Task<Kept?, Never>] = [:]
    /// After a failure Kitsu isn't asked for a while, so pages don't wait for it one after another.
    private var pausedUntil = Date.distantPast

    init(session: URLSession = .uncached, folder: URL? = KitsuClient.defaultFolder, now: @escaping @Sendable () -> Date = { Date() }) {
        self.session = session
        self.file = folder?.appendingPathComponent("banners.json")
        self.now = now
    }

    static var defaultFolder: URL? {
        AnimeCatalog.defaultFolder?.deletingLastPathComponent().appendingPathComponent("Kitsu", isDirectory: true)
    }

    /// The address of an anime's banner; nil when Kitsu has none, or can't be reached and none is kept.
    /// - Parameter use: As for TMDB. An old answer comes at once; what renewing it brings is there the next time.
    func banner(malID: Int, _ use: TMDBClient.Use = .init()) async -> String? {
        let known = kept[malID]
        if use.keptOnly { return known?.banner }
        if use.policy == .fresh, let known {
            if now().timeIntervalSince(known.fetched) < Self.maxAge(known.banner) { return known.banner }
            if use.prefersKept, known.banner != nil {
                Task { await ask(malID) }
                return known.banner
            }
        }
        if use.policy == .fresh, now() < pausedUntil { return known?.banner }
        return await ask(malID)?.banner ?? known?.banner
    }

    /// Banners rarely change; one that is missing may come any day, most of all a new season's.
    private static func maxAge(_ banner: String?) -> TimeInterval {
        banner == nil ? BocchiConstants.Cache.kitsuMissing : BocchiConstants.Cache.kitsu
    }

    /// One request for everyone asking about the anime meanwhile. It goes on when a caller stops waiting.
    /// - Returns: Nil when Kitsu didn't answer.
    @discardableResult private func ask(_ malID: Int) async -> Kept? {
        if let running = inFlight[malID] { return await running.value }
        let task = Task { () -> Kept? in
            do {
                let answer = Kept(fetched: now(), banner: try await Self.fetch(malID, session))
                kept[malID] = answer
                pausedUntil = .distantPast
                write()
                return answer
            } catch {
                pausedUntil = now().addingTimeInterval(BocchiConstants.Cache.kitsuPause)
                Log.network.error("Kitsu \(malID, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        inFlight[malID] = task
        defer { inFlight[malID] = nil }
        return await task.value
    }

    // MARK: - Requests

    private nonisolated struct Answer: Decodable {
        struct Item: Decodable { var attributes: Attributes? }
        struct Attributes: Decodable { var coverImage: Cover? }
        struct Cover: Decodable { var original: String? }
        /// The anime the MyAnimeList id belongs to; missing when Kitsu doesn't have it.
        var included: [Item]?
    }

    @concurrent private static func fetch(_ malID: Int, _ session: URLSession) async throws -> String? {
        var address = URLComponents(string: "https://kitsu.app/api/edge/mappings")!
        address.queryItems = [URLQueryItem(name: "filter[externalSite]", value: "myanimelist/anime"),
                              URLQueryItem(name: "filter[externalId]", value: String(malID)),
                              URLQueryItem(name: "include", value: "item"), URLQueryItem(name: "fields[anime]", value: "coverImage")]
        var request = URLRequest(url: address.url!)
        request.setValue("application/vnd.api+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        guard let banner = try JSONDecoder().decode(Answer.self, from: data).included?.first?.attributes?.coverImage?.original,
              let url = URL(string: banner), url.scheme == "https" else { return nil }
        if let width = await width(of: url, session), width < BocchiConstants.Artwork.smallestBanner { return nil }
        return banner
    }

    /// Kitsu tells the sizes of its scaled copies only, so it is read from the start of the picture itself.
    private nonisolated static func width(of url: URL, _ session: URLSession) async -> Int? {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        guard let (data, _) = try? await session.data(for: request),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        return properties[kCGImagePropertyPixelWidth] as? Int
    }

    // MARK: - Keeping

    func clearCache() {
        kept = [:]
        pausedUntil = .distantPast
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    private func read() -> [Int: Kept] {
        guard let file, let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([Int: Kept].self, from: data)) ?? [:]
    }

    private func write() {
        guard let file, let data = try? JSONEncoder().encode(kept) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
