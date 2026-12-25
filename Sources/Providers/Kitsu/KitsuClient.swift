//
//  KitsuClient.swift
//  BocchiPlayer
//
//  Kitsu's banners. Like AniList it has an entry for every season, but banners as large as they were
//  uploaded; TMDB's backdrops are of the whole show. Our server asks it too: the app does so itself only when
//  the server doesn't answer (`BackdropClient`).
//

import Foundation
import ImageIO
import os
import KitaCore

nonisolated struct KitsuClient: Sendable {
    static let shared = KitsuClient()

    private let session: URLSession
    private let kept: KeptAddresses

    init(session: URLSession = .uncached, folder: URL? = KitsuClient.defaultFolder, now: @escaping @Sendable () -> Date = { Date() }) {
        self.session = session
        // Banners rarely change; one that is missing may come any day, most of all a new season's.
        kept = KeptAddresses(name: "Kitsu", file: folder?.appendingPathComponent("banners.json"),
                             ages: .init(found: BocchiConstants.Cache.kitsu, missing: BocchiConstants.Cache.kitsuMissing,
                                         standIn: BocchiConstants.Cache.kitsuMissing), now: now)
    }

    static var defaultFolder: URL? {
        AnimeCatalog.defaultFolder?.deletingLastPathComponent().appendingPathComponent("Kitsu", isDirectory: true)
    }

    /// The address of an anime's banner; nil when Kitsu has none, or can't be reached and none is kept.
    func banner(malID: Int, _ use: TMDBClient.Use = .init()) async -> String? {
        await kept.answer(malID, use) { [session] _ in .init(address: try await Self.fetch(malID, session)) }?.address
    }

    func clearCache() async { await kept.clear() }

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
}
