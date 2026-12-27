//
//  BackdropClient.swift
//  BocchiPlayer
//
//  The backdrop of a series from another service than TMDB, whose own goes first while only one season is out.
//  Our server picks it and says where it is; the picture itself comes from that service.
//  Crunchyroll and Netflix have one for a whole show, mostly of its newest season, so an older season takes
//  Kitsu's banner, which is its own.
//
//  Without the server (its address is in `Secrets.plist`), seasons still get Kitsu's, and everything else TMDB's.
//

import Foundation
import KitaCore

nonisolated struct BackdropClient: Sendable {
    static let shared = BackdropClient()

    /// Kitsu's banner by MyAnimeList id.
    typealias Kitsu = @Sendable (Int, TMDBClient.Use) async -> String?

    private let server: String?
    private let session: URLSession
    private let kitsu: Kitsu
    private let kept: KeptAddresses

    init(server: String? = Secrets.backdropServer, session: URLSession = .uncached, folder: URL? = BackdropClient.defaultFolder,
         kitsu: @escaping Kitsu = { await KitsuClient.shared.banner(malID: $0, $1) }, now: @escaping @Sendable () -> Date = { Date() }) {
        self.server = server
        self.session = session
        self.kitsu = kitsu
        kept = KeptAddresses(name: "Backdrops", file: folder?.appendingPathComponent("backdrops.json"),
                             ages: .init(found: BocchiConstants.Cache.backdrop, missing: BocchiConstants.Cache.backdropMissing,
                                         standIn: BocchiConstants.Cache.backdropStandIn), now: now)
    }

    static var defaultFolder: URL? {
        AnimeCatalog.defaultFolder?.deletingLastPathComponent().appendingPathComponent("Backdrops", isDirectory: true)
    }

    /// - Parameters:
    ///   - placed: Where the series is at TMDB; nil when the anime id list doesn't have it, mostly as its season
    ///     is new.
    ///   - hasTMDBs: Whether TMDB has one.
    /// - Returns: Nil when there is none, or TMDB's is better.
    func backdrop(for media: ALMedia, placed: TMDBPlacement?, hasTMDBs: Bool = false, _ use: TMDBClient.Use = .init()) async -> String? {
        let question = Question(media, placed)
        if question.season == .only, hasTMDBs {
            // A card can't tell that the next season is only announced: kept for it, as "none".
            if placed?.hasNewerSeason == true, media.relations != nil, !use.keptOnly {
                _ = await kept.answer(media.id, question: Self.tmdbs, .init()) { _ in .init(address: nil) }
            }
            return nil
        }
        // A card knows neither all links nor the sequels: what the page found out is better.
        let answer = await kept.answer(media.id, question: media.relations == nil ? nil : question.query, use) { [session] asked in
            // Old, but the page's question: as the card's, it might be answered with another season's picture.
            if asked == Self.tmdbs { return .init(address: nil) }
            return try await Self.fetch(server, asked ?? question.query, session)
        }
        if let answer { return answer.address }
        guard question.season != .only, let id = media.idMal else { return nil }
        return await kitsu(id, use)
    }

    /// The server's picture also for a show with one season out, where TMDB's goes first. That one isn't kept.
    func asked(for media: ALMedia, placed: TMDBPlacement?, question: String) async throws -> String? {
        if Question.season(media, placed) == .newest { return await backdrop(for: media, placed: placed, .init(prefersKept: true)) }
        return try await Self.fetch(server, question, session).address
    }

    /// Kept instead of a question to the server, when the page found that TMDB's picture goes first.
    private static let tmdbs = "tmdb"

    func clearCache() async { await kept.clear() }

    /// What the server needs to know.
    struct Question: Sendable {
        /// `only`: no other season is out.
        enum Season: String, Sendable { case only, newest, older }

        let season: Season
        let query: String

        init(_ media: ALMedia, _ placed: TMDBPlacement?) {
            season = Self.season(media, placed)
            var items = ["anilist=\(media.id)", "season=\(season.rawValue)"]
            if let id = media.idMal { items.append("mal=\(id)") }
            if let id = placed?.tvID { items.append("tv=\(id)") }
            if let id = Self.id(in: media, site: "Crunchyroll", /\/series\/([A-Z0-9]{8,12})(?:\/|$)/) { items.append("crunchyroll=\(id)") }
            if let id = Self.id(in: media, site: "Netflix", /\/title\/([0-9]+)/) { items.append("netflix=\(id)") }
            query = items.joined(separator: "&")
        }

        /// The newest is the last that has begun: the id list has seasons that are only announced, too.
        static func season(_ media: ALMedia, _ placed: TMDBPlacement?) -> Season {
            if let placed, !placed.isShared { return .only }
            let season = amongSeveral(media, placed)
            // The later ones are only announced.
            return season == .newest && placed?.hasOlderSeason == false ? .only : season
        }

        private static func amongSeveral(_ media: ALMedia, _ placed: TMDBPlacement?) -> Season {
            let sequels = media.relations?.edges?.filter { $0.relationType == "SEQUEL" }.map(\.node)
            let begun = sequels?.filter { $0.status != "NOT_YET_RELEASED" } ?? []
            // A film is no later season, but one may come after it.
            if begun.contains(where: { ["TV", "TV_SHORT", "ONA", nil].contains($0.format) }) { return .older }
            guard let placed else { return .newest }
            if !begun.isEmpty, placed.hasNewerSeason { return .older }
            if media.isAiring { return .newest }
            if media.status == "NOT_YET_RELEASED" { return .older }
            return sequels == nil && placed.hasNewerSeason ? .older : .newest
        }

        private static func id(in media: ALMedia, site: String, _ pattern: Regex<(Substring, Substring)>) -> String? {
            for link in media.externalLinks ?? [] where link.site == site {
                if let match = link.url?.firstMatch(of: pattern) { return String(match.1) }
            }
            return nil
        }
    }

    private struct Reply: Decodable {
        var url: String?
        var isFinal: Bool?
    }

    @concurrent private static func fetch(_ server: String?, _ query: String, _ session: URLSession) async throws -> KeptAddresses.Answer {
        guard let server, let url = URL(string: "\(server)?\(query)") else { throw URLError(.badURL) }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        let address = reply.url.flatMap { URL(string: $0)?.scheme == "https" ? $0 : nil }
        return .init(address: address, isStandIn: reply.isFinal == false)
    }
}
